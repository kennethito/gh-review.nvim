-- :GHReviewComments: every comment thread of the open review in a quickfix
-- list, one line per thread, sorted by file then line, tagged with where it
-- goes (destination.thread_tag).
--
-- Jumping lands in the review, not in a plain file: a base-side comment's line
-- is an old line number, and commit and PR scopes show the head in a scratch
-- buffer. Every entry therefore points at one hidden "router" buffer, with the
-- file shown through the entry's `module` and the target in its `user_data`:
--   - <CR> in the quickfix window, while our list is the current one, opens
--     the target with diff.open directly.
--   - :cnext, :cprev, :cc (and ]q / [q) load the router into a window; its
--     BufEnter puts that window's own buffer back (or closes the window when
--     that buffer was a scratch pane, wiped as it left), then opens the target.
--
-- The list is ours by id: re-running the command replaces it in place, and it
-- refreshes itself when the threads change (state.on_threads_changed) for as
-- long as it is in the quickfix stack. Other lists are never touched.

local state = require("gh_review.state")

local M = {}

M.TITLE = "gh-review comments"

local list_id = nil
local router = nil
local scheduled = false

local function comments_of(t)
  return state.get(state.get(t, "comments", {}), "nodes", {})
end

-- Our list's id, while it is still in the quickfix stack (lists pushed off its
-- end are gone).
local function our_list()
  if list_id and vim.fn.getqflist({ id = list_id }).id == list_id then return list_id end
  list_id = nil
  return nil
end

local function is_current()
  return our_list() ~= nil and vim.fn.getqflist({ id = 0 }).id == list_id
end

-- The buffer every entry points at. Not named gh-review://..., which closing
-- the review wipes and the auto-refresh counts as part of the review.
local function router_buf()
  if router and vim.api.nvim_buf_is_valid(router) then return router end
  router = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_name(router, "[gh-review comments]")
  vim.bo[router].modifiable = false
  vim.api.nvim_create_autocmd("BufEnter", {
    buffer = router,
    callback = function()
      local win, previous = vim.api.nvim_get_current_win(), vim.fn.bufnr("#")
      -- After the jump has finished: it still sets the cursor in this window.
      vim.schedule(function() M.route(win, previous) end)
    end,
  })
  return router
end

-- One quickfix item per thread, sorted by path, line, side and id.
function M.items()
  local diff = require("gh_review.diff")
  local destination = require("gh_review.destination")
  local rows = {}
  for _, t in pairs(state.get_threads()) do
    rows[#rows + 1] = {
      t = t,
      path = state.get(t, "path", ""),
      line = diff.thread_line(t),
      side = state.get(t, "diffSide", "RIGHT"),
      id = tostring(state.get(t, "id", "")),
    }
  end
  table.sort(rows, function(a, b)
    if a.path ~= b.path then return a.path < b.path end
    if a.line ~= b.line then return a.line < b.line end
    if a.side ~= b.side then return a.side < b.side end
    return a.id < b.id
  end)
  local buf = router_buf()
  local items = {}
  for _, r in ipairs(rows) do
    local nodes = comments_of(r.t)
    local first = nodes[1] and state.get(nodes[1], "body", "") or ""
    first = vim.trim((vim.split(first:gsub("\r", ""), "\n", { plain = true })[1] or ""))
    local text = destination.thread_tag(r.t) .. " " .. first
    local replies = #nodes - 1
    if replies > 0 then
      text = text .. string.format(" (+%d repl%s)", replies, replies == 1 and "y" or "ies")
    end
    items[#items + 1] = {
      bufnr = buf,
      lnum = r.line,
      module = r.path,
      text = text,
      valid = 1,
      user_data = { gh_review = true, id = r.id, path = r.path, line = r.line, side = r.side },
    }
  end
  return items
end

-- Replace our list's items, keeping the current entry on the same thread.
local function replace(items)
  local old = vim.fn.getqflist({ id = list_id, idx = 0, items = 0 })
  local current = old.items[old.idx]
  local current_id = current and type(current.user_data) == "table" and current.user_data.id
  local idx = math.min(math.max(old.idx, 1), math.max(#items, 1))
  for i, item in ipairs(items) do
    if item.user_data.id == current_id then idx = i break end
  end
  local what = { id = list_id, items = items, title = M.TITLE }
  if #items > 0 then what.idx = idx end
  vim.fn.setqflist({}, "r", what)
end

-- Make our list the current one, moving through the stack.
local function make_current()
  local ours = vim.fn.getqflist({ id = list_id, nr = 0 }).nr
  local cur = vim.fn.getqflist({ nr = 0 }).nr
  if ours < cur then
    vim.cmd("silent colder " .. (cur - ours))
  elseif ours > cur then
    vim.cmd("silent cnewer " .. (ours - cur))
  end
end

-- Rebuild our list in place, if it exists. Never creates or opens it.
function M.refresh()
  if not our_list() then return end
  replace(M.items())
end

-- Threads changed: refresh once, after the current change (and any quickfix
-- jump in progress) has finished.
function M.changed()
  if scheduled or not our_list() then return end
  scheduled = true
  vim.schedule(function()
    scheduled = false
    M.refresh()
  end)
end

-- The review closed: empty our list, which stays in the stack and refills when
-- a review opens again.
function M.clear()
  if not our_list() then return end
  vim.fn.setqflist({}, "r", { id = list_id, items = {}, title = M.TITLE })
end

-- Open an entry's comment in the review: its file's diff, its side's pane, its line.
function M.jump(target)
  if type(target) ~= "table" or not target.gh_review then return end
  if not require("gh_review").is_open() then
    print("No review open: :GHReview opens one")
    return
  end
  -- show_diff falls back to the current window when there is no pane to reuse.
  if vim.bo.buftype == "quickfix" then vim.cmd("wincmd p") end
  require("gh_review.diff").open(target.path, {
    line = target.line > 0 and target.line or nil,
    side = target.side,
  })
end

-- A quickfix command loaded the router into `win`: put back the buffer it had
-- (`previous`), then open the current entry.
function M.route(win, previous)
  if not vim.api.nvim_win_is_valid(win) or vim.api.nvim_win_get_buf(win) ~= router then return end
  -- From the quickfix window Vim may split a new window for the jump, whose
  -- alternate buffer is the list itself: nothing to put back there.
  if previous ~= -1 and previous ~= router and vim.api.nvim_buf_is_valid(previous)
    and vim.bo[previous].buftype ~= "quickfix" then
    vim.api.nvim_win_set_buf(win, previous)
  elseif #vim.api.nvim_tabpage_list_wins(vim.api.nvim_win_get_tabpage(win)) > 1 then
    -- A scratch pane (bufhidden=wipe) is gone; the diff rebuilds its panes.
    vim.api.nvim_win_close(win, true)
  else
    vim.api.nvim_win_set_buf(win, vim.api.nvim_create_buf(true, false))
  end
  if vim.api.nvim_win_is_valid(win) then vim.api.nvim_set_current_win(win) end
  if not is_current() then return end
  local list = vim.fn.getqflist({ id = list_id, idx = 0, items = 0 })
  local item = list.items[list.idx]
  if item then M.jump(item.user_data) end
end

-- <CR> in a quickfix window: ours opens the comment in the review; any other
-- list, or a location list, does what <CR> always does.
local function enter()
  local info = vim.fn.getwininfo(vim.api.nvim_get_current_win())[1]
  if (info and info.loclist == 1) or not is_current() then
    vim.cmd('exe "normal! \\<CR>"')
    return
  end
  local idx = vim.fn.line(".")
  vim.fn.setqflist({}, "a", { id = list_id, idx = idx })
  local item = vim.fn.getqflist({ id = list_id, items = 0 }).items[idx]
  if item then M.jump(item.user_data) end
end
M.enter = enter

local function map_enter(bufnr)
  vim.keymap.set("n", "<CR>", enter, { buffer = bufnr, desc = "gh-review: open the comment in the review" })
end

local augroup = vim.api.nvim_create_augroup("gh_review_comments", { clear = true })
vim.api.nvim_create_autocmd("FileType", {
  group = augroup,
  pattern = "qf",
  callback = function(ev) map_enter(ev.buf) end,
})

state.on_threads_changed = M.changed

-- :GHReviewComments. Fill (or replace in place) our list with every thread of
-- the open review and open it at the bottom.
function M.open()
  local items = M.items()
  if our_list() then
    replace(items)
    make_current()
  else
    vim.fn.setqflist({}, " ", { nr = "$", items = items, title = M.TITLE })
    list_id = vim.fn.getqflist({ nr = "$", id = 0 }).id
    make_current()
  end
  vim.cmd("botright copen")
  map_enter(vim.api.nvim_get_current_buf())
  if #items == 0 then print("No comments in this review yet") end
end

-- For tests.
function M.list_id() return our_list() end

return M
