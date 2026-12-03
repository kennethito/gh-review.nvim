-- Tests for :GHReviewComments: every thread in a quickfix list, its tags, the
-- list kept current in place, and jumps (<CR>, :cnext, :cc) that land in the
-- review on the comment's side.

local h = require("test.helpers")
local repo = require("test.git_repo")
local fixtures = require("test.fixtures")
local state = require("gh_review.state")
local gh_review = require("gh_review")
local config = require("gh_review.config")
local diff = require("gh_review.diff")
local thread = require("gh_review.thread")
local local_store = require("gh_review.local_store")
local comments = require("gh_review.comments")

config.setup(h.classic({ turn = { watch = false } }))
local_store.drafts_dir = vim.fn.tempname()

local function printed(fn)
  local said = {}
  local real = print
  print = function(...) said[#said + 1] = table.concat(vim.tbl_map(tostring, { ... }), " ") end
  local ok, err = pcall(fn)
  print = real
  if not ok then error(err, 2) end
  return table.concat(said, "\n")
end

local function ours()
  return vim.fn.getqflist({ id = comments.list_id(), items = 0, title = 0, idx = 0 })
end

local function texts()
  local out = {}
  for _, item in ipairs(ours().items) do
    out[#out + 1] = string.format("%s:%d %s", item.module, item.lnum, item.text)
  end
  return out
end

local function stack_size()
  return vim.fn.getqflist({ nr = "$" }).nr
end

-- Let the scheduled refresh (or route) run.
local function settle()
  vim.wait(50, function() return false end)
end

local function comment(body, extra)
  return vim.tbl_extend("force", { body = body, author = { login = "alice" }, createdAt = "2025-01-15T00:00:00Z",
    pullRequestReview = { state = "COMMENTED" } }, extra or {})
end

local function gh_thread(id, path, fields, bodies)
  local nodes = {}
  for _, b in ipairs(bodies) do nodes[#nodes + 1] = comment(b) end
  return vim.tbl_extend("force", { id = id, path = path, diffSide = "RIGHT", isResolved = false, isOutdated = false,
    comments = { nodes = nodes } }, fields)
end

h.run_test("With no review open it only says so", function()
  local before = stack_size()
  h.assert_match("No review open", printed(function() gh_review.comments() end))
  h.assert_equal(before, stack_size(), "no list made")
  h.assert_true(vim.api.nvim_get_commands({}).GHReviewComments ~= nil, "command registered")
end)

-- PR scope, with threads as GitHub and the drafts store give them.
state.set_pr(fixtures.mock_pr_data())
state.set_threads({
  gh_thread("T_pub", "src/b.lua", { line = 10 }, { "Rename this\nsecond line", "ok", "done" }),
  gh_thread("T_res", "src/a.lua", { line = 5, isResolved = true }, { "Typo" }),
  gh_thread("local_thread_1", "src/a.lua", { line = 2 }, { "Draft words" }),
  gh_thread("local_thread_2", "src/a.lua", { line = 3, agent_only = true }, { "For the agent" }),
  gh_thread("T_old", "src/a.lua", { line = vim.NIL, originalLine = 7, isOutdated = true, diffSide = "LEFT" },
    { "Old code" }),
})

h.run_test("Entries cover every file, sorted by file then line, with tags and reply counts", function()
  gh_review.comments()
  h.assert_equal("quickfix", vim.bo.buftype, "the list is open and focused")
  h.assert_equal("gh-review comments", ours().title)
  h.assert_equal(table.concat({
    "src/a.lua:2 [GitHub draft] Draft words",
    "src/a.lua:3 [agent] For the agent",
    "src/a.lua:5 [on GitHub · resolved] Typo",
    "src/a.lua:7 [on GitHub · outdated · base] Old code",
    "src/b.lua:10 [on GitHub] Rename this (+2 replies)",
  }, "\n"), table.concat(texts(), "\n"))
  h.assert_match("^src/a.lua|2| %[GitHub draft%]", vim.fn.getline(1), "the file shows, not the router buffer")
end)

h.run_test("A reply of yours on a GitHub thread is tagged, with one reply counted", function()
  local t = gh_thread("T_reply", "src/c.lua", { line = 1 }, { "Why?" })
  table.insert(t.comments.nodes, comment("Because", { draft = true, pullRequestReview = { state = "PENDING" } }))
  h.assert_equal("[on GitHub · + draft reply]", require("gh_review.destination").thread_tag(t))
  local items
  state.set_thread(t.id, t)
  settle()
  items = texts()
  h.assert_equal("src/c.lua:1 [on GitHub · + draft reply] Why? (+1 reply)", items[#items])
  state.set_threads(vim.tbl_filter(function(x) return x.id ~= "T_reply" end, vim.tbl_values(state.get_threads())))
  settle()
end)

h.run_test("Enter opens the comment in the review with its path, line and side", function()
  local real_open = diff.open
  local got
  diff.open = function(path, opts) got = { path = path, line = opts.line, side = opts.side } end
  vim.fn.win_gotoid(vim.fn.getqflist({ winid = 0 }).winid)
  vim.api.nvim_win_set_cursor(0, { 4, 0 })
  vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
  diff.open = real_open
  h.assert_equal("src/a.lua", got and got.path)
  h.assert_equal(7, got.line)
  h.assert_equal("LEFT", got.side)
  h.assert_equal(4, ours().idx, "the list's current entry follows")
  h.assert_true(vim.bo.buftype ~= "quickfix", "focus left the list")
end)

h.run_test("Re-running replaces the list in place, and other lists are left alone", function()
  local id, size = comments.list_id(), stack_size()
  gh_review.comments()
  h.assert_equal(id, comments.list_id())
  h.assert_equal(size, stack_size(), "no new list pushed")

  vim.fn.setqflist({}, " ", { nr = "$", title = "other", items = { { filename = "x.txt", lnum = 1, text = "mine" } } })
  local other = vim.fn.getqflist({ id = 0 }).id
  local t = gh_thread("T_new", "src/b.lua", { line = 20 }, { "New one" })
  state.set_thread(t.id, t)
  settle()
  h.assert_equal(6, #ours().items, "ours refreshed")
  h.assert_equal(other, vim.fn.getqflist({ id = 0 }).id, "the other list stays current")
  local o = vim.fn.getqflist({ id = other, items = 0, title = 0 })
  h.assert_equal("other", o.title)
  h.assert_equal(1, #o.items)
  h.assert_equal("mine", o.items[1].text)

  local size2 = stack_size()
  gh_review.comments()
  h.assert_equal(id, vim.fn.getqflist({ id = 0 }).id, "re-running makes ours current again")
  h.assert_equal(size2, stack_size())
end)

h.run_test("A refresh keeps the current entry on the same thread", function()
  vim.fn.setqflist({}, "a", { id = comments.list_id(), idx = 5 })
  h.assert_match("Rename this", ours().items[5].text)
  local t = gh_thread("T_first", "src/a.lua", { line = 1 }, { "Top" })
  state.set_thread(t.id, t)
  settle()
  h.assert_equal(6, ours().idx)
  h.assert_match("Rename this", ours().items[6].text)
end)

h.run_test("Closing the review empties the list but keeps it", function()
  gh_review.close_silently()
  h.assert_equal(0, #ours().items)
  h.assert_equal("gh-review comments", ours().title)
end)

-- A local branch review: the head pane is the real file.
vim.cmd("silent! cclose")
vim.cmd("only")
local dir = repo.feature_repo()
vim.cmd.cd(dir)
gh_review.open("branch main")
diff.open("a.txt")
repo.wait_for(function() return state.get_left_bufnr() ~= -1 end, "the diff to open")

h.run_test("Comments added and sent through the review refresh the list", function()
  settle()
  h.assert_equal(0, #ours().items, "nothing yet")
  -- A comment written in the comment buffer and saved.
  thread.open_new("a.txt", 4, 4, "RIGHT")
  local bufnr = state.get_thread_bufnr()
  vim.api.nvim_buf_set_lines(bufnr, vim.b[bufnr].gh_review_reply_start - 1, -1, false, { "Shout less" })
  vim.api.nvim_buf_call(bufnr, function() vim.cmd("write") end)
  thread.close_thread_buffer()
  settle()
  h.assert_equal("a.txt:4 [agent · not sent] Shout less", table.concat(texts(), "\n"))

  -- A base-side comment from the store, picked up by a refresh.
  local_store.add_thread({ path = "a.txt", line = 2, diffSide = "LEFT", left_base = state.get_merge_base_oid() },
    "Was lower case")
  gh_review.refresh_threads()
  settle()
  h.assert_equal("a.txt:2 [agent · not sent · base] Was lower case", texts()[1])

  local ids = {}
  for id in pairs(state.get_threads()) do ids[#ids + 1] = id end
  local_store.mark_sent(ids)
  local_store.set_resolved(ids[1], true)
  gh_review.reload_local()
  settle()
  local all = table.concat(texts(), "\n")
  h.assert_match("%[agent · sent · resolved", all)
  h.assert_false(all:find("not sent"), "both sent")
end)

local function files_shown()
  return vim.fn.bufwinid(state.get_files_bufnr()) ~= -1
end

-- Wait for a jump to land in a pane ("LEFT" / "RIGHT") at a line.
local function landed(side, line)
  repo.wait_for(function()
    local buf = side == "LEFT" and state.get_left_bufnr() or state.get_right_bufnr()
    return buf ~= -1 and vim.api.nvim_get_current_buf() == buf and vim.fn.line(".") == line
  end, side .. " pane at line " .. line)
end

local function windows_of(buftype)
  local n = 0
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.bo[vim.api.nvim_win_get_buf(w)].buftype == buftype then n = n + 1 end
  end
  return n
end

h.run_test(":cc and :cnext land in the review, on the comment's side", function()
  gh_review.comments()
  -- From the files list: the base-side comment opens in the base pane.
  vim.fn.win_gotoid(vim.fn.bufwinid(state.get_files_bufnr()))
  vim.cmd("cc 1")
  landed("LEFT", 2)
  h.assert_true(files_shown(), "the files list is still there")

  -- From the base pane: the head-side comment opens in the head pane.
  vim.cmd("cnext")
  landed("RIGHT", 4)
  h.assert_equal(dir .. "/a.txt", vim.api.nvim_buf_get_name(0), "the real file")
  h.assert_true(files_shown())
  h.assert_true(vim.fn.bufwinid(state.get_left_bufnr()) ~= -1, "base pane shown beside it")

  -- From the head pane, back again.
  vim.cmd("cprev")
  landed("LEFT", 2)
  for _, w in ipairs(vim.api.nvim_list_wins()) do
    h.assert_true(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(w)):find("gh%-review comments") == nil,
      "the router buffer is never left in a window")
  end
end)

h.run_test("In the unified view a base-side comment lands on its head line", function()
  diff.toggle_view()
  repo.wait_for(function() return diff.view_mode() == "unified" end, "the unified view")
  -- From the quickfix window, as the command leaves it.
  vim.fn.win_gotoid(vim.fn.getqflist({ winid = 0 }).winid)
  vim.cmd("cc 1")
  landed("RIGHT", 2)
  vim.cmd("cnext")
  landed("RIGHT", 4)
  h.assert_equal(1, windows_of("quickfix"), "one list window")
  diff.toggle_view()
  repo.wait_for(function() return diff.view_mode() ~= "unified" end, "back to side by side")
end)

h.run_test("<CR> on another list does what <CR> always does", function()
  vim.fn.setqflist({}, " ", { nr = "$", title = "other", items = { { filename = dir .. "/e.txt", lnum = 1, text = "mine" } } })
  vim.cmd("botright copen")
  local real_open, called = diff.open, false
  diff.open = function() called = true end
  vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
  diff.open = real_open
  h.assert_false(called, "the review is not involved")
  h.assert_equal(dir .. "/e.txt", vim.api.nvim_buf_get_name(0))
  vim.cmd("buffer " .. state.get_right_bufnr())
  gh_review.comments()
end)

h.run_test("A scope switch refreshes the list", function()
  gh_review.set_scope("uncommitted")
  settle()
  -- The base-side comment belongs to the branch base; the head-side one shows everywhere.
  h.assert_equal(1, #ours().items)
  h.assert_match("a.txt:4", texts()[1])
end)

-- A commit review: the head pane is a scratch buffer, wiped when replaced.
h.run_test("In a commit review :cc from the scratch head pane rebuilds the diff at the comment", function()
  gh_review.close_silently()
  vim.cmd("silent! cclose")
  vim.cmd("only")
  local cdir, sha = repo.commits_repo()
  vim.cmd.cd(cdir)
  gh_review.open("commit " .. sha.c4)
  diff.open("a.txt")
  repo.wait_for(function() return state.get_left_bufnr() ~= -1 end, "the commit diff")
  thread.open_new("a.txt", 4, 4, "RIGHT")
  local bufnr = state.get_thread_bufnr()
  vim.api.nvim_buf_set_lines(bufnr, vim.b[bufnr].gh_review_reply_start - 1, -1, false, { "Why four" })
  vim.api.nvim_buf_call(bufnr, function() vim.cmd("write") end)
  thread.close_thread_buffer()
  settle()
  h.assert_equal("a.txt:4 [agent · not sent] Why four", table.concat(texts(), "\n"))

  gh_review.comments()
  local old_right = state.get_right_bufnr()
  vim.fn.win_gotoid(vim.fn.bufwinid(old_right))
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  vim.cmd("cc 1")
  repo.wait_for(function()
    local r = state.get_right_bufnr()
    return r ~= -1 and vim.api.nvim_get_current_buf() == r and vim.fn.line(".") == 4
  end, "the head pane at line 4")
  h.assert_match("^gh%-review://RIGHT/a.txt", vim.api.nvim_buf_get_name(0))
  h.assert_true(files_shown())
  h.assert_true(vim.fn.bufwinid(state.get_left_bufnr()) ~= -1, "base pane shown")
  local review_wins = 0
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.bo[vim.api.nvim_win_get_buf(w)].buftype ~= "quickfix" then review_wins = review_wins + 1 end
  end
  h.assert_equal(3, review_wins, "files list, base and head: no stray window")
end)

h.run_test("In a commit review :cc from the quickfix window leaves one list window", function()
  vim.fn.win_gotoid(vim.fn.getqflist({ winid = 0 }).winid)
  vim.cmd("cc 1")
  landed("RIGHT", 4)
  h.assert_equal(1, windows_of("quickfix"), "the split Vim made for the jump is closed, not given the list")
  -- The rebuilt panes may take a little height from the files list (the
  -- scratch head pane is wiped by the jump and split again); it stays shown.
  h.assert_true(vim.api.nvim_win_get_height(vim.fn.bufwinid(state.get_files_bufnr())) > 2, "the files list stays shown")
end)

h.write_results("/tmp/gh_review_test_comments.txt")
