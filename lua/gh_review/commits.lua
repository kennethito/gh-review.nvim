-- Commit scope: the words that name a commit or a range of them, and the
-- commit list that chooses one or a range. The git side (resolving a ref, listing commits) is
-- in local_git.lua.

local local_git = require("gh_review.local_git")
local config = require("gh_review.config")

local M = {}

local function short(sha)
  return sha:sub(1, 7)
end

local function plural(n, word)
  return string.format("%d %s%s", n, word, n == 1 and "" or "s")
end

-- The files list's first line.
function M.title(commit)
  if commit.kind == "range" then
    return string.format("Commits %s (%s)", commit.display, plural(commit.count, "commit"))
  end
  local vs = commit.root_commit and "root commit" or ("vs " .. short(commit.base))
  return string.format("Commit %s: %s (%s)", short(commit.head), commit.subject, vs)
end

-- How a comment names what it is about, for the agent: its lines are those of
-- the commit, not of the file as it is now.
function M.label(commit)
  if commit.kind == "range" then
    return string.format("commits %s (lines as of %s)", commit.display, short(commit.head))
  end
  return string.format("commit %s (%s)", short(commit.head), commit.subject)
end

-- "abc1234  Fix the thing  · Kito, 3 days ago": one line of the commit list.
function M.format_item(entry)
  return string.format("%s  %s  · %s, %s", entry.short, entry.subject, entry.author, entry.date)
end

-- What the list reviews for a selection of its entries, newest and oldest
-- (the same entry for one line): that commit's own ref, or a range from the
-- oldest one's parent through the newest, both included. The base comes from
-- resolving the oldest commit, so a root commit compares with git's empty
-- tree. Full shas, so R keeps reviewing these commits whatever moves.
function M.selection_arg(root, newest, oldest)
  if newest.sha == oldest.sha then return newest.sha end
  local resolved, err = local_git.resolve_commit(root, oldest.sha)
  if not resolved then return nil, err end
  return resolved.base .. ".." .. newest.sha
end

-- ------- The commit list -------

local BUF_NAME = "gh-review://commits"
local ns = vim.api.nvim_create_namespace("gh_review_commits")

local list = { bufnr = -1, winid = -1, return_win = -1, root = nil, entries = {} }

function M.list_bufnr()
  return list.bufnr
end

function M.is_open()
  return list.winid ~= -1 and vim.api.nvim_win_is_valid(list.winid)
end

-- Close the list and go back to the window it was opened from.
function M.close()
  if M.is_open() then
    -- The last window cannot be closed (E444): empty it instead.
    if not pcall(vim.api.nvim_win_close, list.winid, true) then
      vim.api.nvim_win_call(list.winid, function() vim.cmd("enew") end)
    end
  end
  list.winid = -1
  if list.bufnr ~= -1 and vim.api.nvim_buf_is_valid(list.bufnr) then
    vim.api.nvim_buf_delete(list.bufnr, { force = true })
  end
  list.bufnr = -1
  if list.return_win ~= -1 and vim.api.nvim_win_is_valid(list.return_win) then
    vim.api.nvim_set_current_win(list.return_win)
  end
  list.return_win = -1
end

local function choose(first, last)
  local lo, hi = math.min(first, last), math.max(first, last)
  local newest, oldest = list.entries[lo], list.entries[hi]
  if not newest or not oldest then return end
  local arg, err = M.selection_arg(list.root, newest, oldest)
  M.close()
  if not arg then
    vim.notify("[gh-review] " .. (err or "Cannot review those commits"), vim.log.levels.ERROR)
    return
  end
  require("gh_review").set_scope("commit", arg)
end

local function choose_line()
  local row = vim.fn.line(".")
  choose(row, row)
end

-- Visual <CR>: the selection's two ends, read while still in visual mode
-- ('< and '> are only set once it ends).
local function choose_selection()
  local first, last = vim.fn.line("v"), vim.fn.line(".")
  vim.api.nvim_feedkeys(vim.keycode("<Esc>"), "nx", false)
  choose(first, last)
end

-- Action declaration for the commit list, for its keymaps and the `?` help.
local ACTIONS = {
  open  = {
    { "n", choose_line,      "Review a commit, or the selected range" },
    { "x", choose_selection, "Review the selected commits" },
  },
  close = { { "n", function() M.close() end, "Close the commit list" } },
  help  = { { "n", function() require("gh_review.help").open() end, "Show keys and commands" } },
}

M.ACTIONS = ACTIONS

-- The shas the open commit review covers, to mark them in the list.
local function reviewed_shas(root)
  local state = require("gh_review.state")
  if state.get_scope() ~= "commit" then return {} end
  local commit = state.get_local_info().commit
  if not commit then return {} end
  local shas = {}
  if commit.kind == "commit" then
    shas[commit.head] = true
    return shas
  end
  local ok, out = local_git.git(root, { "rev-list", commit.base .. ".." .. commit.head })
  if ok then
    for sha in vim.gsplit(vim.trim(out), "\n", { plain = true }) do
      if sha ~= "" then shas[sha] = true end
    end
  end
  return shas
end

local function winbar()
  local keys = config.options.keymaps.commits
  local parts = {}
  if config.first_key(keys.open) then
    local open = config.key_label(config.first_key(keys.open))
    parts[#parts + 1] = open .. " review · V" .. open .. " range"
  end
  local text = "Commits on " .. local_git.branch(list.root)
  if #parts > 0 then text = text .. " · " .. table.concat(parts, " · ") end
  return text:gsub("%%", "%%%%") .. require("gh_review.help").winbar_hint("commits")
end

-- List the current branch's recent commits, newest first, in a split at the
-- bottom: <CR> reviews one, a visual selection a range of them, q closes.
function M.open_list()
  local root = local_git.root()
  if not root then
    vim.notify("[gh-review] Not in a git repository", vim.log.levels.ERROR)
    return
  end
  local entries, err = local_git.recent_commits(root, config.options.commits.limit)
  if not entries or #entries == 0 then
    vim.notify("[gh-review] No commits to review" .. ((err and err ~= "") and (": " .. err) or ""),
      vim.log.levels.ERROR)
    return
  end
  if M.is_open() then M.close() end
  list.root, list.entries = root, entries
  list.return_win = vim.api.nvim_get_current_win()

  local bufnr = vim.api.nvim_create_buf(false, true)
  pcall(vim.api.nvim_buf_set_name, bufnr, BUF_NAME)
  local lines = {}
  for i, entry in ipairs(entries) do lines[i] = M.format_item(entry) end
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  vim.bo[bufnr].buftype = "nofile"
  vim.bo[bufnr].bufhidden = "wipe"
  vim.bo[bufnr].swapfile = false
  vim.bo[bufnr].modifiable = false
  vim.bo[bufnr].filetype = "gh-review-commits"

  local reviewed = reviewed_shas(root)
  for i, entry in ipairs(entries) do
    local width = #entry.short
    vim.api.nvim_buf_set_extmark(bufnr, ns, i - 1, 0, { end_col = width, hl_group = "Identifier" })
    local meta = lines[i]:find("  · ", width + 3, true)
    if meta then
      vim.api.nvim_buf_set_extmark(bufnr, ns, i - 1, meta - 1, { end_col = #lines[i], hl_group = "Comment" })
    end
    if reviewed[entry.sha] then
      vim.api.nvim_buf_set_extmark(bufnr, ns, i - 1, 0, { line_hl_group = "GHReviewCommitsCurrent" })
    end
  end

  vim.cmd("botright split")
  local winid = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(winid, bufnr)
  vim.api.nvim_win_set_height(winid, math.max(3, math.min(#entries, config.options.files_size.bottom)))
  require("gh_review.win").no_folds(winid)
  vim.wo[winid].wrap = false
  vim.wo[winid].number = false
  vim.wo[winid].relativenumber = false
  vim.wo[winid].signcolumn = "no"
  vim.wo[winid].list = false
  vim.wo[winid].cursorline = true
  vim.wo[winid].winfixheight = true
  -- A split made from a diff pane inherits its diff and binding options.
  vim.wo[winid].diff = false
  vim.wo[winid].scrollbind = false
  vim.wo[winid].cursorbind = false
  list.bufnr, list.winid = bufnr, winid
  vim.wo[winid].winbar = winbar()
  vim.api.nvim_win_set_cursor(winid, { 1, 0 })

  config.apply_keymaps(bufnr, "commits", ACTIONS)
  -- Closing the window by other means (:q, <C-w>c) forgets the list too.
  vim.api.nvim_create_autocmd("BufWipeout", {
    buffer = bufnr,
    once = true,
    callback = function()
      if list.bufnr == bufnr then
        list.bufnr, list.winid = -1, -1
      end
    end,
  })
end

-- Short shas of recent commits, for command-line completion.
function M.recent_shas(limit)
  local root = local_git.root()
  if not root then return {} end
  local ok, out = local_git.git(root, { "log", "-n", tostring(limit), "--format=%h" })
  if not ok then return {} end
  return vim.split(vim.trim(out), "\n", { plain = true, trimempty = true })
end

return M
