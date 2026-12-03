-- Tests for the commit scope: one commit or a range, read from git, with a
-- commit list to choose one or a range.

local h = require("test.helpers")
local repo = require("test.git_repo")
local state = require("gh_review.state")
local gh_review = require("gh_review")
local config = require("gh_review.config")
local local_store = require("gh_review.local_store")
local thread = require("gh_review.thread")
local diff = require("gh_review.diff")
local files = require("gh_review.files")
local agent = require("gh_review.agent")
local send_panel = require("gh_review.send_panel")
local autorefresh = require("gh_review.autorefresh")
local commits = require("gh_review.commits")
local local_git = require("gh_review.local_git")

-- The real herdr watcher must not run against the temp repo.
config.setup(h.classic({ turn = { watch = false } }))
autorefresh.delay = 40

local dir, sha = repo.commits_repo()
vim.cmd.cd(dir)

local function short(s) return s:sub(1, 7) end

local function files_by_path()
  local result = {}
  for _, f in ipairs(state.get_changed_files()) do result[f.path] = f end
  return result
end

local function count(t)
  local n = 0
  for _ in pairs(t) do n = n + 1 end
  return n
end

-- Open the diff of a file in the current review and wait for it to show.
local function open_diff(path)
  diff.close_diff()
  diff.open(path)
  repo.wait_for(function()
    return state.get_left_bufnr() ~= -1 and state.get_diff_path() == path
      and vim.fn.bufwinid(state.get_right_bufnr()) ~= -1
  end, "the diff of " .. path)
end

local function buffer_lines(bufnr)
  return vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
end

local function title()
  return vim.api.nvim_buf_get_lines(state.get_files_bufnr(), 0, 1, false)[1]
end

local function notifications(fn)
  local messages = {}
  local original = vim.notify
  vim.notify = function(msg) messages[#messages + 1] = msg end
  local ok, err = pcall(fn)
  vim.notify = original
  if not ok then error(err, 0) end
  return messages
end

-- Write a comment on a line of the open diff's head pane, through the thread buffer.
local function comment_on(path, line, body)
  thread.open_new(path, line, line, "RIGHT")
  local bufnr = state.get_thread_bufnr()
  local reply_start = vim.b[bufnr].gh_review_reply_start
  vim.api.nvim_buf_set_lines(bufnr, reply_start - 1, -1, false, { body })
  vim.api.nvim_buf_call(bufnr, function() vim.cmd("write") end)
end

-- ------- Resolving what a scope argument names -------

h.run_test("A sha opens exactly that commit's files, against its first parent", function()
  gh_review.open("commit " .. sha.c2)

  h.assert_equal("commit", state.get_scope())
  h.assert_true(state.is_local_mode())
  local changed = files_by_path()
  h.assert_equal(2, count(changed))
  h.assert_equal("MODIFIED", changed["a.txt"].changeType)
  h.assert_equal("ADDED", changed["d.txt"].changeType)
  h.assert_equal(sha.c1, state.get_merge_base_oid())
  h.assert_equal(sha.c2, state.get_head_oid())
  h.assert_equal("commit " .. sha.c2, "commit " .. state.get_local_info().arg, "the argument as typed is kept")
  h.assert_equal(sha.c2, state.get_local_info().commit.head)
  h.assert_equal(sha.c1 .. ".." .. sha.c2, state.get_local_info().commit.key)
end)

h.run_test("A short sha and HEAD~1 resolve to full shas", function()
  gh_review.set_scope("commit", short(sha.c3))
  local changed = files_by_path()
  h.assert_equal(2, count(changed))
  h.assert_equal("DELETED", changed["b.txt"].changeType)
  h.assert_equal("RENAMED", changed["e.txt"].changeType)
  h.assert_equal("c.txt", changed["e.txt"].previousPath)
  h.assert_equal(sha.c3, state.get_head_oid(), "stored as the full sha")
  h.assert_equal(short(sha.c3), state.get_local_info().arg, "and the typed argument too")

  -- HEAD is the merge, so HEAD~1 is its first parent.
  gh_review.set_scope("commit", "HEAD~1")
  h.assert_equal(sha.c4, state.get_head_oid())
  h.assert_equal(sha.c3, state.get_merge_base_oid())
  h.assert_equal(1, count(files_by_path()))
  h.assert_equal("HEAD~1", state.get_local_info().arg)
end)

h.run_test("A root commit is diffed against the empty tree", function()
  gh_review.set_scope("commit", sha.c1)
  h.assert_equal(local_git.EMPTY_TREE, state.get_merge_base_oid())
  local changed = files_by_path()
  h.assert_equal(3, count(changed))
  for _, f in pairs(changed) do h.assert_equal("ADDED", f.changeType) end
  h.assert_match("^Commit " .. short(sha.c1) .. ": initial %(root commit%)$", title())
end)

h.run_test("A merge commit shows what it brought in over its first parent", function()
  gh_review.set_scope("commit", sha.m)
  h.assert_equal(sha.c4, state.get_merge_base_oid())
  local changed = files_by_path()
  h.assert_equal(1, count(changed))
  h.assert_equal("ADDED", changed["f.txt"].changeType)
end)

h.run_test("A tag names its commit", function()
  repo.git(dir, { "tag", "v-two", sha.c2 })
  gh_review.set_scope("commit", "v-two")
  h.assert_equal(sha.c2, state.get_head_oid())
end)

h.run_test("A..B compares B with A itself", function()
  gh_review.set_scope("commit", sha.c1 .. ".." .. sha.c3)
  h.assert_equal(sha.c1, state.get_merge_base_oid())
  h.assert_equal(sha.c3, state.get_head_oid())
  local changed = files_by_path()
  h.assert_equal(4, count(changed))
  h.assert_equal("MODIFIED", changed["a.txt"].changeType)
  h.assert_equal("ADDED", changed["d.txt"].changeType)
  h.assert_equal("DELETED", changed["b.txt"].changeType)
  h.assert_equal("RENAMED", changed["e.txt"].changeType)
  h.assert_equal("Commits " .. short(sha.c1) .. ".." .. short(sha.c3) .. " (2 commits)", title())
end)

h.run_test("A...B compares B with the merge base", function()
  gh_review.set_scope("commit", sha.c4 .. "..." .. sha.s1)
  h.assert_equal(sha.c2, state.get_merge_base_oid(), "the merge base of main's c4 and side's s1")
  h.assert_equal(sha.s1, state.get_head_oid())
  local changed = files_by_path()
  h.assert_equal(1, count(changed))
  h.assert_equal("ADDED", changed["f.txt"].changeType)
  h.assert_equal("Commits " .. short(sha.c4) .. "..." .. short(sha.s1) .. " (1 commit)", title())
end)

h.run_test("A missing side of a range means HEAD", function()
  gh_review.set_scope("commit", sha.c4 .. "..")
  h.assert_equal(sha.c4, state.get_merge_base_oid())
  h.assert_equal(sha.m, state.get_head_oid())
end)

h.run_test("The files list is titled with the commit and its parent", function()
  gh_review.set_scope("commit", sha.c2)
  h.assert_equal("Commit " .. short(sha.c2) .. ": edit a, add d (vs " .. short(sha.c1) .. ")", title())
  h.assert_equal("Test, " .. os.date("%Y-%m-%d"), vim.api.nvim_buf_get_lines(state.get_files_bufnr(), 2, 3, false)[1],
    "the author and date sit under the header")
end)

h.run_test("An unknown ref is reported and leaves the open review alone", function()
  gh_review.set_scope("uncommitted")
  local before = state.get_files_bufnr()
  local messages = notifications(function() gh_review.set_scope("commit", "no-such-ref") end)
  h.assert_equal(1, #messages)
  h.assert_match("Unknown commit: no%-such%-ref", messages[1])
  h.assert_equal("uncommitted", state.get_scope())
  h.assert_equal(before, state.get_files_bufnr())
  h.assert_true(vim.api.nvim_buf_is_valid(before))

  messages = notifications(function() gh_review.set_scope("commit", "--output=/tmp/x") end)
  h.assert_match("Unknown commit", messages[1], "a ref that looks like an option is refused")
  messages = notifications(function() gh_review.set_scope("commit", sha.c1 .. ".." .. "nope") end)
  h.assert_match("Unknown revision: nope", messages[1])
  h.assert_equal("uncommitted", state.get_scope())
end)

-- ------- The head pane is read from git -------

h.run_test("The head pane is a read-only scratch buffer holding the file at the commit", function()
  gh_review.set_scope("commit", sha.c2)
  h.assert_false(state.is_local_checkout())
  open_diff("a.txt")

  local right = state.get_right_bufnr()
  h.assert_equal("gh-review://RIGHT/a.txt", vim.api.nvim_buf_get_name(right))
  h.assert_equal("nofile", vim.bo[right].buftype)
  h.assert_false(vim.bo[right].modifiable)
  h.assert_equal("TWO", buffer_lines(right)[2])
  h.assert_equal("two", buffer_lines(state.get_left_bufnr())[2], "the base is the parent's file")

  -- The working tree is not what is shown: it can change under the review.
  repo.write(dir, "a.txt", { "working", "tree", "only" })
  open_diff("a.txt")
  h.assert_equal("TWO", buffer_lines(state.get_right_bufnr())[2])
  h.assert_equal(5, #buffer_lines(state.get_right_bufnr()))

  h.assert_false(pcall(vim.cmd, "write"), ":w has nothing to write to")
  repo.git(dir, { "checkout", "-q", "--", "a.txt" })
end)

h.run_test("The winbars name the commit and its parent", function()
  local left = vim.wo[vim.fn.bufwinid(state.get_left_bufnr())].winbar
  local right = vim.wo[vim.fn.bufwinid(state.get_right_bufnr())].winbar
  h.assert_match("base %(" .. short(sha.c1) .. "%)$", left)
  h.assert_match("commit · a%.txt · at " .. short(sha.c2), right)
end)

h.run_test("A renamed file's base comes from its old path, a deleted file's head is empty", function()
  gh_review.set_scope("commit", sha.c3)
  open_diff("e.txt")
  h.assert_equal("sea", buffer_lines(state.get_left_bufnr())[1])
  h.assert_equal("sea", buffer_lines(state.get_right_bufnr())[1])

  open_diff("b.txt")
  h.assert_equal("bee", buffer_lines(state.get_left_bufnr())[1])
  h.assert_equal("", table.concat(buffer_lines(state.get_right_bufnr()), "\n"))
end)

h.run_test("A root commit's files have an empty base", function()
  gh_review.set_scope("commit", sha.c1)
  open_diff("a.txt")
  h.assert_equal("", table.concat(buffer_lines(state.get_left_bufnr()), "\n"))
  h.assert_equal("one", buffer_lines(state.get_right_bufnr())[1])
end)

h.run_test("The unified view draws on the scratch head buffer", function()
  gh_review.set_scope("commit", sha.c2)
  config.options.diff_view = "unified"
  open_diff("a.txt")
  local right = state.get_right_bufnr()
  h.assert_equal("gh-review://RIGHT/a.txt", vim.api.nvim_buf_get_name(right))
  local hunks = vim.b[right].gh_review_unified_hunks
  h.assert_true(hunks ~= nil, "hunks are drawn")
  h.assert_equal(1, #hunks)
  h.assert_equal(2, hunks[1][3], "the changed line")
  local marks = vim.api.nvim_buf_get_extmarks(right, require("gh_review.unified").ns, 0, -1, { details = true })
  local virt = 0
  for _, m in ipairs(marks) do if m[4].virt_lines then virt = virt + 1 end end
  h.assert_equal(1, virt, "the removed line is drawn above")
  h.assert_match("unified: at " .. short(sha.c2) .. " vs base", vim.wo[vim.fn.bufwinid(right)].winbar)

  -- And from the unified view to side by side and back.
  diff.toggle_view()
  repo.wait_for(function()
    local rwin = vim.fn.bufwinid(state.get_right_bufnr())
    return rwin ~= -1 and vim.wo[rwin].diff and vim.b[state.get_right_bufnr()].gh_review_unified_hunks == nil
  end, "the side-by-side view")
  h.assert_equal("two", buffer_lines(state.get_left_bufnr())[2])
  diff.toggle_view()
  repo.wait_for(function() return vim.b[state.get_right_bufnr()].gh_review_unified_hunks ~= nil end, "unified view")
  diff.toggle_view()
  repo.wait_for(function() return vim.b[state.get_right_bufnr()].gh_review_unified_hunks == nil end, "side by side again")
  config.options.diff_view = "split"
end)

h.run_test("Keys that need the working tree explain themselves", function()
  local said = {}
  local real_print = _G.print
  _G.print = function(msg) said[#said + 1] = msg end
  diff.goto_file()
  _G.print = real_print
  h.assert_match("not available when reviewing a commit", said[1])

  gh_review.set_scope("commit", sha.c2)
  h.assert_match("not available when reviewing a commit", require("gh_review.stack.view").unavailable())
  gh_review.set_scope("uncommitted")
  h.assert_equal(nil, require("gh_review.stack.view").unavailable(), "the stack view is back in a working-tree scope")
  h.assert_true(state.is_local_checkout())
  h.assert_equal("", state.get_head_oid(), "the commit's head is cleared on the way out")
end)

-- ------- Comments -------

h.run_test("A comment on a commit line is anchored to the commit and tagged with it", function()
  gh_review.set_scope("commit", sha.c2)
  open_diff("a.txt")
  comment_on("a.txt", 2, "Why uppercase?")

  local path = local_store.path_for_commits(dir)
  h.assert_true(vim.uv.fs_stat(path) ~= nil, "saved in the repository-wide commit store")
  h.assert_match("/gh%-review/commits/reviews%.json$", path)
  local unsent = local_store.unsent(sha.c1 .. ".." .. sha.c2)
  h.assert_equal(1, #unsent)
  h.assert_equal("TWO", unsent[1].anchor[1])
  h.assert_equal(sha.c1 .. ".." .. sha.c2, unsent[1].commit)
  h.assert_equal("commit " .. short(sha.c2) .. " (edit a, add d)", unsent[1].commit_label)
  h.assert_equal(0, #local_store.unsent(), "not among the comments outside commit reviews")
  h.assert_equal(1, #state.get_threads_for_file("a.txt"))
end)

h.run_test("The comment stays where it was written when the working-tree file changes", function()
  repo.write(dir, "a.txt", { "inserted", "also inserted", "one", "two", "three" })
  gh_review.refresh_threads()
  local t = state.get_threads_for_file("a.txt")[1]
  h.assert_equal(2, t.line, "not moved to follow the working tree")
  h.assert_false(t.isOutdated)

  -- A reply and a resolve re-anchor too, and must not read the working tree either.
  thread.open(t.id)
  local bufnr = state.get_thread_bufnr()
  local reply_start = vim.b[bufnr].gh_review_reply_start
  vim.api.nvim_buf_set_lines(bufnr, reply_start - 1, -1, false, { "A reply" })
  vim.api.nvim_buf_call(bufnr, function() vim.cmd("write") end)
  t = state.get_threads_for_file("a.txt")[1]
  h.assert_equal(2, #t.comments.nodes)
  h.assert_equal(2, t.line)
  h.assert_false(t.isOutdated)

  thread.open(t.id)
  vim.api.nvim_buf_call(state.get_thread_bufnr(), function()
    vim.fn.maparg("<C-r>", "n", false, true).callback()
  end)
  t = state.get_threads_for_file("a.txt")[1]
  h.assert_true(t.isResolved)
  h.assert_equal(2, t.line)
  h.assert_false(t.isOutdated)
  local_store.set_resolved(t.id, false)
  gh_review.refresh_threads()
  repo.git(dir, { "checkout", "-q", "--", "a.txt" })
end)

h.run_test("A comment shows only on the commit it was written on", function()
  gh_review.set_scope("commit", sha.c3)
  h.assert_equal(0, count(state.get_threads()), "not on another commit")
  gh_review.set_scope("commit", sha.c1 .. ".." .. sha.c3)
  h.assert_equal(0, count(state.get_threads()), "nor on a range that merely contains it")
  gh_review.set_scope("uncommitted")
  h.assert_equal(0, count(state.get_threads()), "nor in a working-tree scope")
  gh_review.set_scope("branch", "main")
  h.assert_equal(0, count(state.get_threads()))
  gh_review.set_scope("commit", sha.c2)
  h.assert_equal(1, count(state.get_threads()), "back on its own commit")
  -- The same two shas, whichever way they are typed, are the same review.
  gh_review.set_scope("commit", sha.c1 .. ".." .. sha.c2)
  h.assert_equal(1, count(state.get_threads()))
end)

h.run_test("A working-tree comment is absent from a commit review", function()
  gh_review.set_scope("uncommitted")
  local_store.add_thread({ path = "a.txt", line = 1, diffSide = "RIGHT", anchor = { "one" }, anchor_total = 1 },
    "working tree note")
  gh_review.refresh_threads()
  h.assert_equal(1, count(state.get_threads()))
  gh_review.set_scope("commit", sha.c2)
  for _, t in pairs(state.get_threads()) do
    h.assert_equal(sha.c1 .. ".." .. sha.c2, t.commit, "only commit comments")
  end
  h.assert_equal(1, count(state.get_threads()))
end)

h.run_test("Left-side comments belong to their commit too", function()
  gh_review.set_scope("commit", sha.c2)
  open_diff("a.txt")
  thread.open_new("a.txt", 2, 2, "LEFT")
  local bufnr = state.get_thread_bufnr()
  vim.api.nvim_buf_set_lines(bufnr, vim.b[bufnr].gh_review_reply_start - 1, -1, false, { "was two" })
  vim.api.nvim_buf_call(bufnr, function() vim.cmd("write") end)
  h.assert_equal(2, count(state.get_threads()))
  gh_review.set_scope("commit", sha.c3)
  h.assert_equal(0, count(state.get_threads()))
  gh_review.set_scope("commit", sha.c2)
  h.assert_equal(2, count(state.get_threads()))
end)

h.run_test("Sent and copied text names the commit", function()
  gh_review.set_scope("commit", sha.c2)
  local delivered
  local original = agent.send
  agent.send = function(text, root, cb)
    delivered = { text = text, root = root }
    cb(true, "stub agent")
  end
  gh_review.send()
  send_panel.act("<CR>")
  agent.send = original

  local label = "In commit " .. short(sha.c2) .. " %(edit a, add d%), "
  h.assert_match("%d%. " .. label .. "a%.txt:2 %(base%)\n   > two\n   Comment: was two", delivered.text)
  h.assert_match("%d%. " .. label .. "a%.txt:2\n   > TWO\n   Comment: Why uppercase%?\n   Reply %(you%): A reply",
    delivered.text)
  h.assert_equal(dir, delivered.root)
  h.assert_equal(0, #local_store.unsent(sha.c1 .. ".." .. sha.c2), "marked sent")
  h.assert_match("^commit " .. short(sha.c2) .. " · 2 threads$", gh_review.statusline())

  local_store.add_thread({ path = "a.txt", line = 4, diffSide = "RIGHT", anchor = { "four" }, anchor_total = 1,
    commit = sha.c1 .. ".." .. sha.c2, commit_label = commits.label(state.get_local_info().commit) }, "copy me")
  gh_review.refresh_threads()
  h.assert_match("^commit " .. short(sha.c2) .. " · 1 unsent · 3 threads$", gh_review.statusline())
  gh_review.copy()
  send_panel.act("<CR>")
  h.assert_match("%d%. " .. label .. "a%.txt:4\n   > four\n   Comment: copy me", vim.fn.getreg('"'))
end)

h.run_test("A range's comments say the lines are as of its head", function()
  local range = sha.c1 .. ".." .. sha.c3
  gh_review.set_scope("commit", range)
  open_diff("a.txt")
  comment_on("a.txt", 4, "range note")
  h.assert_equal(1, #local_store.unsent(sha.c1 .. ".." .. sha.c3))
  local text = agent.message(local_store.unsent(sha.c1 .. ".." .. sha.c3))
  h.assert_match("1%. In commits " .. short(sha.c1) .. "%.%." .. short(sha.c3) .. " %(lines as of "
    .. short(sha.c3) .. "%), a%.txt:4", text)
  for _, t in ipairs(local_store.unsent(sha.c1 .. ".." .. sha.c2)) do
    h.assert_true(t.comments.nodes[1].body ~= "range note", "the single commit does not get the range's comment")
  end
end)

h.run_test("Discarding unsent comments touches only this commit review", function()
  gh_review.set_scope("commit", sha.c1 .. ".." .. sha.c3)
  local_store.add_thread({ path = "a.txt", line = 1, diffSide = "RIGHT", anchor = { "one" }, anchor_total = 1,
    commit = sha.c1 .. ".." .. sha.c2 }, "on the single commit")
  local real_select = vim.ui.select
  vim.ui.select = function(_, _, cb) cb("Yes", 1) end
  gh_review.discard_review()
  vim.ui.select = real_select
  h.assert_equal(0, #local_store.unsent(sha.c1 .. ".." .. sha.c3))
  h.assert_equal(2, #local_store.unsent(sha.c1 .. ".." .. sha.c2), "another commit's comments are kept")
  -- The working tree's comments live in the branch's own file, which is not touched.
  local branch_file = table.concat(vim.fn.readfile(local_store.path_for(dir, "main")), "\n")
  h.assert_true(branch_file:find("working tree note", 1, true) ~= nil, "the branch's comments are kept")
end)

-- ------- Viewed marks -------

h.run_test("Viewed marks are kept per commit, set from the files list", function()
  gh_review.set_scope("commit", sha.c2)
  local winid = vim.fn.bufwinid(state.get_files_bufnr())
  vim.fn.win_gotoid(winid)
  for lnum, line in ipairs(vim.api.nvim_buf_get_lines(state.get_files_bufnr(), 0, -1, false)) do
    if line:find("a.txt", 1, true) and line:find("^%[") then
      vim.api.nvim_win_set_cursor(winid, { lnum, 0 })
    end
  end
  files.ACTIONS.toggle_viewed[1][2]()
  h.assert_true(state.is_file_checked("a.txt"))
  h.assert_true(local_store.viewed("commit:" .. sha.c1 .. ".." .. sha.c2)["a.txt"], "kept under the commit's key")

  gh_review.set_scope("commit", sha.c4)
  h.assert_false(state.is_file_checked("a.txt"), "another commit has its own marks")
  gh_review.set_scope("commit", sha.c2)
  h.assert_true(state.is_file_checked("a.txt"))
  gh_review.set_scope("uncommitted")
  h.assert_false(state.is_file_checked("a.txt"), "and a working-tree scope does not see it")
  h.assert_equal(nil, local_store.viewed("uncommitted")["a.txt"])
end)

-- ------- Refresh -------

-- Count calls to reload_local, passing them through.
local reloads = 0
local real_reload = gh_review.reload_local
gh_review.reload_local = function(opts)
  reloads = reloads + 1
  return real_reload(opts)
end

h.run_test("Auto-refresh does nothing in a commit review, even after another scope started it", function()
  gh_review.set_scope("uncommitted")
  h.assert_true(pcall(vim.api.nvim_get_autocmds, { group = "GHReviewAutoRefresh" }), "started in a working-tree scope")
  gh_review.set_scope("commit", sha.c2)
  h.assert_false(pcall(vim.api.nvim_get_autocmds, { group = "GHReviewAutoRefresh" }), "stopped for a commit")

  local before = reloads
  vim.api.nvim_exec_autocmds("FocusGained", {})
  vim.api.nvim_exec_autocmds("BufWritePost", { buffer = 0 })
  vim.wait(250)
  h.assert_equal(before, reloads)

  -- Even if a reload were already scheduled, it would not run.
  autorefresh.start()
  vim.api.nvim_exec_autocmds("FocusGained", {})
  vim.wait(250)
  h.assert_equal(before, reloads, "guarded where it runs, too")
  autorefresh.stop()
end)

h.run_test("R re-resolves HEAD~1 and follows new commits", function()
  repo.git(dir, { "checkout", "-q", "main" })
  gh_review.set_scope("commit", "HEAD~1")
  h.assert_equal(sha.c4, state.get_head_oid())
  open_diff("a.txt")

  repo.write(dir, "g.txt", { "gee" })
  repo.git(dir, { "add", "-A" })
  repo.git(dir, { "commit", "-q", "-m", "add g" })
  sha.g = repo.git(dir, { "rev-parse", "HEAD" })

  gh_review.refresh_threads()
  h.assert_equal(sha.m, state.get_head_oid(), "HEAD~1 is now the merge")
  h.assert_equal(sha.c4, state.get_merge_base_oid())
  h.assert_equal(1, count(files_by_path()))
  h.assert_true(files_by_path()["f.txt"] ~= nil)
  h.assert_equal("HEAD~1", state.get_local_info().arg)
  h.assert_match("^Commit " .. short(sha.m), title())
end)

h.run_test("R keeps the commit on screen while a comment is being written", function()
  gh_review.set_scope("commit", "HEAD~1")
  local shown = state.get_head_oid()
  h.assert_equal(sha.m, shown)
  open_diff("a.txt")
  thread.open_new("a.txt", 1, 1, "RIGHT")
  local draft = state.get_thread_bufnr()

  repo.write(dir, "i.txt", { "eye" })
  repo.git(dir, { "add", "-A" })
  repo.git(dir, { "commit", "-q", "-m", "add i" })
  sha.i = repo.git(dir, { "rev-parse", "HEAD" })

  gh_review.refresh_threads()
  h.assert_equal(shown, state.get_head_oid(), "still the commit the comment is about")
  h.assert_equal(draft, state.get_thread_bufnr())

  thread.close_thread_buffer()
  gh_review.refresh_threads()
  h.assert_equal(sha.g, state.get_head_oid(), "HEAD~1 after the comment is closed")
  -- Put HEAD back where later tests expect it.
  repo.git(dir, { "reset", "-q", "--hard", sha.g })
end)

h.run_test("R on a range whose head moved reloads the head pane", function()
  gh_review.set_scope("commit", sha.c1 .. "..HEAD")
  open_diff("a.txt")
  h.assert_equal("FOUR", buffer_lines(state.get_right_bufnr())[4])

  repo.write(dir, "a.txt", { "one", "TWO", "three", "FOUR", "fifth", "sixth" })
  repo.git(dir, { "add", "-A" })
  repo.git(dir, { "commit", "-q", "-m", "grow a" })
  sha.h = repo.git(dir, { "rev-parse", "HEAD" })

  gh_review.refresh_threads()
  h.assert_equal(sha.h, state.get_head_oid())
  repo.wait_for(function()
    local right = state.get_right_bufnr()
    return right ~= -1 and vim.api.nvim_buf_is_valid(right) and #buffer_lines(right) == 6
      and vim.fn.bufwinid(right) ~= -1
  end, "the head pane to show the new commit")
  h.assert_equal("sixth", buffer_lines(state.get_right_bufnr())[6])
end)

-- ------- The commit list -------

local function press(keys)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), "mx", false)
end

local function list_lines()
  return buffer_lines(commits.list_bufnr())
end

-- The list's line for a commit, found by its short sha.
local function row_of(s)
  for i, l in ipairs(list_lines()) do
    if l:sub(1, 7) == short(s) then return i end
  end
  error("no line for " .. short(s))
end

-- Visually select the lines of two commits in the open list and press <CR>.
local function select_range(top, bottom)
  local from, to = row_of(top), row_of(bottom)
  vim.fn.win_gotoid(vim.fn.bufwinid(commits.list_bufnr()))
  vim.api.nvim_win_set_cursor(0, { from, 0 })
  press("V" .. (to > from and ((to - from) .. "j") or "") .. "<CR>")
end

h.run_test("The commit list shows the branch's recent commits, newest first, on the cursor's first line", function()
  gh_review.set_scope("uncommitted")
  gh_review.pick_commit()
  h.assert_true(commits.is_open())
  local bufnr = commits.list_bufnr()
  h.assert_equal(bufnr, vim.api.nvim_get_current_buf(), "the list has focus")
  local lines = list_lines()
  local log = vim.split(repo.git(dir, { "log", "--format=%h" }), "\n", { trimempty = true })
  h.assert_equal(#log, #lines)
  for i, s in ipairs(log) do
    h.assert_equal(s, lines[i]:sub(1, #s), "line " .. i)
  end
  h.assert_equal(short(sha.h), lines[1]:sub(1, 7), "newest first")
  h.assert_match("^" .. short(sha.h) .. "  grow a  · Test, .+", lines[1])
  h.assert_equal(1, vim.api.nvim_win_get_cursor(0)[1])
  h.assert_false(vim.bo[bufnr].modifiable)
  h.assert_equal("nofile", vim.bo[bufnr].buftype)
  h.assert_match("%? help", vim.wo[vim.fn.bufwinid(bufnr)].winbar)
  commits.close()
end)

h.run_test("<CR> reviews the commit under the cursor and closes the list", function()
  gh_review.set_scope("uncommitted")
  gh_review.pick_commit()
  vim.api.nvim_win_set_cursor(0, { row_of(sha.c3), 0 })
  press("<CR>")
  h.assert_false(commits.is_open())
  h.assert_equal(-1, vim.fn.bufwinid("gh-review://commits"))
  h.assert_equal("commit", state.get_scope())
  h.assert_equal(sha.c3, state.get_head_oid())
  h.assert_equal(sha.c2 .. ".." .. sha.c3, state.get_local_info().commit.key)
  h.assert_equal("commit", state.get_local_info().commit.kind)
end)

h.run_test("A visual selection reviews the range from the oldest commit through the newest", function()
  gh_review.set_scope("uncommitted")
  gh_review.pick_commit()
  select_range(sha.c4, sha.c2)
  h.assert_false(commits.is_open())
  h.assert_equal("n", vim.api.nvim_get_mode().mode, "visual mode ended")
  local commit = state.get_local_info().commit
  h.assert_equal("range", commit.kind)
  h.assert_equal(sha.c1, state.get_merge_base_oid(), "base is the oldest commit's parent")
  h.assert_equal(sha.c4, state.get_head_oid(), "head is the newest commit")
  h.assert_equal(sha.c1 .. ".." .. sha.c4, commit.key)
  local changed = files_by_path()
  h.assert_equal("ADDED", changed["d.txt"].changeType, "from the oldest commit")
  h.assert_equal("RENAMED", changed["e.txt"].changeType, "from the middle one")
  h.assert_equal("DELETED", changed["b.txt"].changeType)
  h.assert_equal(2, changed["a.txt"].additions, "a.txt edited in the oldest and the newest")
  h.assert_equal("Commits " .. short(sha.c1) .. ".." .. short(sha.c4) .. " (3 commits)", title())
  h.assert_match("commits " .. short(sha.c1) .. "%.%." .. short(sha.c4), gh_review.statusline())
end)

h.run_test("A picked range shares its comments with the same range typed", function()
  gh_review.set_scope("commit", sha.c1 .. ".." .. sha.c4)
  open_diff("a.txt")
  comment_on("a.txt", 4, "range note")
  thread.close_thread_buffer()
  h.assert_equal(1, #local_store.unsent(sha.c1 .. ".." .. sha.c4))

  gh_review.set_scope("uncommitted")
  gh_review.pick_commit()
  select_range(sha.c4, sha.c2)
  h.assert_equal(sha.c1 .. ".." .. sha.c4, state.get_local_info().commit.key)
  h.assert_equal(1, count(state.get_threads()), "the typed range's comment shows")
  local text = agent.message(local_store.unsent(sha.c1 .. ".." .. sha.c4))
  h.assert_match("In commits " .. short(sha.c1) .. "%.%." .. short(sha.c4), text)
  local_store.discard_unsent(sha.c1 .. ".." .. sha.c4)
end)

h.run_test("A one-line visual selection is the single-commit review", function()
  gh_review.set_scope("uncommitted")
  gh_review.pick_commit()
  select_range(sha.c3, sha.c3)
  local commit = state.get_local_info().commit
  h.assert_equal("commit", commit.kind)
  h.assert_equal(sha.c3, state.get_local_info().arg)
  h.assert_equal(sha.c2 .. ".." .. sha.c3, commit.key)
  h.assert_match("^Commit " .. short(sha.c3) .. ": rename c, delete b", title())
end)

h.run_test("A range whose oldest end is the root commit starts from the empty tree", function()
  gh_review.set_scope("uncommitted")
  gh_review.pick_commit()
  select_range(sha.c2, sha.c1)
  local commit = state.get_local_info().commit
  h.assert_equal("range", commit.kind)
  h.assert_equal(local_git.EMPTY_TREE, state.get_merge_base_oid())
  h.assert_equal(sha.c2, state.get_head_oid())
  h.assert_equal(local_git.EMPTY_TREE .. ".." .. sha.c2, commit.key)
  local changed = files_by_path()
  for _, path in ipairs({ "a.txt", "b.txt", "c.txt", "d.txt" }) do
    h.assert_equal("ADDED", changed[path] and changed[path].changeType, path)
  end
  h.assert_equal("Commits empty tree.." .. short(sha.c2) .. " (2 commits)", title())
  open_diff("a.txt")
  h.assert_equal(1, #buffer_lines(state.get_left_bufnr()))
  h.assert_equal("", buffer_lines(state.get_left_bufnr())[1], "the base pane is empty")
  h.assert_equal("TWO", buffer_lines(state.get_right_bufnr())[2])

  -- Typed the same way, it is the same review.
  local typed = local_git.resolve_commit(dir, local_git.EMPTY_TREE .. ".." .. sha.c2)
  h.assert_equal(commit.key, typed.key)
end)

h.run_test("R keeps a picked range on its commits", function()
  gh_review.set_scope("uncommitted")
  gh_review.pick_commit()
  select_range(sha.c4, sha.c3)
  repo.write(dir, "a.txt", { "after", "the", "range" })
  repo.git(dir, { "commit", "-q", "-am", "past the range" })
  gh_review.refresh_threads()
  h.assert_equal(sha.c4, state.get_head_oid())
  h.assert_equal(sha.c2, state.get_merge_base_oid())
  repo.git(dir, { "reset", "-q", "--hard", "HEAD~1" })
end)

h.run_test("q closes the list and changes nothing", function()
  gh_review.set_scope("uncommitted")
  open_diff("e.txt")
  local before = { files = state.get_files_bufnr(), right = state.get_right_bufnr(), path = state.get_diff_path() }
  vim.fn.win_gotoid(vim.fn.bufwinid(state.get_right_bufnr()))
  local from = vim.api.nvim_get_current_win()
  gh_review.pick_commit()
  local list_win = vim.api.nvim_get_current_win()
  h.assert_false(vim.wo[list_win].diff, "opened from a diff pane, the list is not part of the diff")
  h.assert_false(vim.wo[list_win].scrollbind)
  h.assert_false(vim.wo[list_win].cursorbind)
  press("q")
  h.assert_false(commits.is_open())
  h.assert_equal(from, vim.api.nvim_get_current_win(), "back where it was opened")
  h.assert_equal("uncommitted", state.get_scope())
  h.assert_equal(before.files, state.get_files_bufnr())
  h.assert_equal(before.right, state.get_right_bufnr())
  h.assert_equal(before.path, state.get_diff_path())
end)

h.run_test("The list works as the only window", function()
  gh_review.close()
  gh_review.pick_commit()
  vim.cmd("only")
  vim.api.nvim_win_set_cursor(0, { row_of(sha.c2), 0 })
  press("<CR>")
  h.assert_false(commits.is_open())
  h.assert_equal(sha.c2, state.get_head_oid())
  gh_review.close()
  gh_review.pick_commit()
  vim.cmd("only")
  press("q")
  h.assert_false(commits.is_open())
  h.assert_equal(-1, vim.fn.bufwinid("gh-review://commits"))
end)

h.run_test("Without a ref, the commands open the list", function()
  gh_review.set_scope("uncommitted")
  vim.cmd("GHReview commit")
  h.assert_true(commits.is_open())
  commits.close()
  vim.cmd("GHReviewScope commit")
  h.assert_true(commits.is_open())
  commits.close()
end)

h.run_test("The list opens with no review open", function()
  gh_review.close()
  vim.cmd("GHReview commit")
  h.assert_true(commits.is_open())
  vim.api.nvim_win_set_cursor(0, { row_of(sha.c2), 0 })
  press("<CR>")
  h.assert_equal("commit", state.get_scope())
  h.assert_equal(sha.c2, state.get_head_oid())
end)

h.run_test("commits.limit caps the list", function()
  config.setup(h.classic({ commits = { limit = 2 } }))
  gh_review.pick_commit()
  h.assert_equal(2, #list_lines())
  commits.close()
  config.setup(h.classic({ turn = { watch = false } }))
end)

h.run_test("The files list's c key opens the list", function()
  gh_review.set_scope("uncommitted")
  local map = vim.api.nvim_buf_call(state.get_files_bufnr(), function()
    return vim.fn.maparg("c", "n", false, true)
  end)
  h.assert_equal("Scope: pick a commit or range", map.desc)
  h.assert_equal(1, map.buffer)
  map.callback()
  h.assert_true(commits.is_open())
  commits.close()

  -- Off by default in the diff, like the other scope keys.
  h.assert_equal(false, config.options.keymaps.diff.scope_commit)
  h.assert_equal("c", config.options.keymaps.files.scope_commit)
  require("gh_review.help").open()
  local text = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
  require("gh_review.help").close()
  h.assert_match("c%s+Scope: pick a commit or range", text)
end)

h.run_test("The commit list marks the commits under review and is reachable from commit scope", function()
  gh_review.set_scope("commit", sha.c2 .. ".." .. sha.c4)
  vim.api.nvim_buf_call(state.get_files_bufnr(), function()
    vim.fn.maparg("c", "n", false, true).callback()
  end)
  local marked = {}
  local ns = vim.api.nvim_create_namespace("gh_review_commits")
  for _, m in ipairs(vim.api.nvim_buf_get_extmarks(commits.list_bufnr(), ns, 0, -1, { details = true })) do
    if m[4].line_hl_group == "GHReviewCommitsCurrent" then marked[m[2] + 1] = true end
  end
  h.assert_equal(2, count(marked), "c3 and c4")
  h.assert_true(marked[row_of(sha.c3)])
  h.assert_true(marked[row_of(sha.c4)])
  vim.fn.win_gotoid(vim.fn.bufwinid(commits.list_bufnr()))
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  press("<CR>")
  h.assert_equal(sha.h, state.get_head_oid())
end)

h.run_test("The commit list's keys are configurable and listed in the help", function()
  config.setup(h.classic({ keymaps = { commits = { open = "o", help = "g?" } } }))
  gh_review.pick_commit()
  local bufnr = commits.list_bufnr()
  local n = vim.api.nvim_buf_call(bufnr, function() return vim.fn.maparg("o", "n", false, true) end)
  local x = vim.api.nvim_buf_call(bufnr, function() return vim.fn.maparg("o", "x", false, true) end)
  h.assert_equal(1, n.buffer)
  h.assert_equal(1, x.buffer, "visual mapping too")
  h.assert_equal("", vim.api.nvim_buf_call(bufnr, function() return vim.fn.maparg("<CR>", "n") end))
  h.assert_match("g%? help", vim.wo[vim.fn.bufwinid(bufnr)].winbar)
  h.assert_equal("g? help", require("gh_review.help").hint("commits"))
  commits.close()

  local text = table.concat(require("gh_review.help").lines(), "\n")
  h.assert_match("Commit list\n", text)
  h.assert_match("\n  o%s+Review a commit, or the selected range %(also visual%)", text)
  h.assert_match("\n  q%s+Close the commit list", text)
  config.setup(h.classic({ turn = { watch = false } }))

  local warned = notifications(function()
    config.setup(h.classic({ keymaps = { commits = { pick = "x" } } }))
  end)
  h.assert_match('unknown keymap action "pick" for surface "commits"', warned[1])
  warned = notifications(function()
    config.setup(h.classic({ keymaps = { comits = { open = "x" } } }))
  end)
  h.assert_match("expected diff, files, thread, or commits", warned[1])
  config.setup(h.classic({ turn = { watch = false } }))
end)

-- ------- Commands and completion -------

h.run_test("Completion offers the commit scope and, after it, recent short shas", function()
  h.assert_true(vim.tbl_contains(vim.fn.getcompletion("GHReview c", "cmdline"), "commit"))
  h.assert_true(vim.tbl_contains(vim.fn.getcompletion("GHReviewScope co", "cmdline"), "commit"))
  local offered = vim.fn.getcompletion("GHReview commit ", "cmdline")
  h.assert_true(vim.tbl_contains(offered, short(sha.h)), "the newest commit")
  h.assert_true(vim.tbl_contains(offered, short(sha.c1)), "and an old one")
  local narrowed = vim.fn.getcompletion("GHReviewScope commit " .. short(sha.c2):sub(1, 5), "cmdline")
  h.assert_true(vim.tbl_contains(narrowed, short(sha.c2)))
  h.assert_false(vim.tbl_contains(narrowed, short(sha.c1)) and short(sha.c1):sub(1, 5) ~= short(sha.c2):sub(1, 5))
  h.assert_equal(0, #vim.fn.getcompletion("GHReview uncommitted ", "cmdline"), "other scopes take no completion")
  h.assert_equal(0, #vim.fn.getcompletion("GHReview commit " .. short(sha.h) .. " ", "cmdline"), "one ref only")
end)

h.run_test("The commands open a commit by ref", function()
  vim.cmd("GHReview commit " .. sha.c3)
  h.assert_equal("commit", state.get_scope())
  h.assert_equal(sha.c3, state.get_head_oid())
  vim.cmd("GHReviewScope commit " .. sha.c4 .. ".." .. sha.m)
  h.assert_equal(sha.m, state.get_head_oid())
  h.assert_equal(sha.c4, state.get_merge_base_oid())
end)

h.run_test("Close resets the commit review", function()
  gh_review.close()
  h.assert_equal("pr", state.get_scope())
  h.assert_equal("", state.get_head_oid())
  h.assert_false(state.is_local_mode())
end)

h.write_results("/tmp/gh_review_test_commits.txt")
