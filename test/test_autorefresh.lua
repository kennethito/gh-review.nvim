-- Tests for refreshing an open local review on focus, window entry and save.

local h = require("test.helpers")
local repo = require("test.git_repo")
local fixtures = require("test.fixtures")
local state = require("gh_review.state")
local gh_review = require("gh_review")
local config = require("gh_review.config")
local files = require("gh_review.files")
local autorefresh = require("gh_review.autorefresh")

-- The real herdr watcher must not run against the temp repo.
config.setup({ turn = { watch = false } })
autorefresh.delay = 40

local dir = repo.feature_repo()
vim.cmd.cd(dir)

-- Count calls to reload_local, passing them through.
local reloads = 0
local real_reload = gh_review.reload_local
gh_review.reload_local = function(opts)
  reloads = reloads + 1
  return real_reload(opts)
end

local function has_file(path)
  for _, f in ipairs(state.get_changed_files()) do
    if f.path == path then return true end
  end
  return false
end

-- Long enough for a debounced reload to have happened if one was coming.
local function settle()
  vim.wait(250)
end

gh_review.open("uncommitted")

-- A window outside the review for editing files, so the review's own windows
-- keep their buffers.
vim.cmd("topleft new")
local work = vim.api.nvim_get_current_win()
local function edit(path)
  vim.fn.win_gotoid(work)
  vim.cmd("edit " .. vim.fn.fnameescape(path))
end

h.run_test("FocusGained reloads an uncommitted review and picks up a new file", function()
  h.assert_false(has_file("new1.txt"))
  repo.write(dir, "new1.txt", { "hello" })
  local before = reloads
  vim.api.nvim_exec_autocmds("FocusGained", {})
  repo.wait_for(function() return has_file("new1.txt") end, "the new file to be listed")
  h.assert_equal(before + 1, reloads)
end)

h.run_test("Events in a burst make one reload", function()
  repo.write(dir, "new2.txt", { "hello" })
  local before = reloads
  for _ = 1, 5 do vim.api.nvim_exec_autocmds("FocusGained", {}) end
  vim.api.nvim_exec_autocmds("BufWritePost", { buffer = 0, data = nil })
  settle()
  h.assert_equal(before + 1, reloads)
  h.assert_true(has_file("new2.txt"))
end)

h.run_test("Saving a file in the repo reloads", function()
  local before = reloads
  edit(dir .. "/saved.txt")
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "saved" })
  vim.cmd("write")
  repo.wait_for(function() return has_file("saved.txt") end, "the saved file to be listed")
  h.assert_equal(before + 1, reloads)
end)

h.run_test("Saving a file outside the repo does not reload", function()
  local other = vim.fn.resolve(vim.fn.tempname())
  vim.fn.mkdir(other, "p")
  local before = reloads
  edit(other .. "/outside.txt")
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "outside" })
  vim.cmd("write")
  settle()
  h.assert_equal(before, reloads)
end)

h.run_test("Saving inside .git does not reload", function()
  local before = reloads
  edit(dir .. "/.git/NOTE")
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "x" })
  vim.cmd("write")
  settle()
  h.assert_equal(before, reloads)
end)

h.run_test("Nothing is redrawn when the working tree is unchanged", function()
  local rerenders = 0
  local real = files.rerender
  files.rerender = function() rerenders = rerenders + 1; return real() end
  gh_review.reload_local({ only_if_changed = true })
  h.assert_equal(0, rerenders)
  repo.write(dir, "new3.txt", { "hello" })
  gh_review.reload_local({ only_if_changed = true })
  h.assert_equal(1, rerenders)
  h.assert_true(has_file("new3.txt"))
  gh_review.reload_local()
  h.assert_equal(2, rerenders, "a manual refresh always redraws")
  files.rerender = real
end)

h.run_test("An automatic reload keeps the files list cursor", function()
  vim.fn.win_gotoid(vim.fn.bufwinid(state.get_files_bufnr()))
  vim.api.nvim_win_set_cursor(0, { 4, 0 })
  repo.write(dir, "new4.txt", { "hello" })
  vim.api.nvim_exec_autocmds("FocusGained", {})
  repo.wait_for(function() return has_file("new4.txt") end, "the new file")
  h.assert_equal(4, vim.api.nvim_win_get_cursor(0)[1])
end)

h.run_test("Entering the review from another window reloads", function()
  vim.cmd("botright new")
  local outside = vim.api.nvim_get_current_win()
  repo.write(dir, "new5.txt", { "hello" })
  local before = reloads
  h.assert_equal(before, reloads, "leaving the review reloads nothing")
  vim.fn.win_gotoid(vim.fn.bufwinid(state.get_files_bufnr()))
  repo.wait_for(function() return has_file("new5.txt") end, "the new file")
  h.assert_equal(before + 1, reloads)

  vim.api.nvim_win_close(outside, true)
end)

h.run_test("A reload due during insert mode waits until it ends", function()
  local real_mode = vim.fn.mode
  vim.fn.mode = function() return "i" end
  repo.write(dir, "new6.txt", { "hello" })
  local before = reloads
  vim.api.nvim_exec_autocmds("FocusGained", {})
  settle()
  vim.fn.mode = real_mode
  h.assert_equal(before, reloads)
  h.assert_false(has_file("new6.txt"))
  vim.api.nvim_exec_autocmds("InsertLeave", {})
  repo.wait_for(function() return has_file("new6.txt") end, "the reload after insert mode")
end)

h.run_test("gR in a diff pane reloads the review", function()
  gh_review.set_scope("uncommitted")
  require("gh_review.diff").open("a.txt")
  repo.wait_for(function() return state.get_left_bufnr() ~= -1 and state.get_diff_path() == "a.txt" end, "the diff")
  for _, buf in ipairs({ state.get_left_bufnr(), state.get_right_bufnr() }) do
    local map = vim.api.nvim_buf_call(buf, function() return vim.fn.maparg("gR", "n", false, true) end)
    h.assert_equal("Refresh the review", map.desc)
  end
  repo.write(dir, "new7.txt", { "hello" })
  local map = vim.api.nvim_buf_call(state.get_right_bufnr(), function() return vim.fn.maparg("gR", "n", false, true) end)
  local before = reloads
  map.callback()
  h.assert_equal(before + 1, reloads)
  h.assert_true(has_file("new7.txt"))

  -- Opening the diff is itself a hop from a plain buffer into the review, so
  -- let that reload go by; hopping between the panes then asks for none.
  settle()
  before = reloads
  vim.fn.win_gotoid(vim.fn.bufwinid(state.get_left_bufnr()))
  vim.fn.win_gotoid(vim.fn.bufwinid(state.get_right_bufnr()))
  vim.fn.win_gotoid(vim.fn.bufwinid(state.get_files_bufnr()))
  settle()
  h.assert_equal(before, reloads)
end)

h.run_test("auto_refresh.focus = false stops the focus and window triggers", function()
  config.options.auto_refresh.focus = false
  repo.write(dir, "new8.txt", { "hello" })
  local before = reloads
  vim.api.nvim_exec_autocmds("FocusGained", {})
  vim.cmd("botright new")
  local outside = vim.api.nvim_get_current_win()
  vim.fn.win_gotoid(vim.fn.bufwinid(state.get_files_bufnr()))
  settle()
  h.assert_equal(before, reloads)
  vim.api.nvim_win_close(outside, true)

  -- Saving still works.
  edit(dir .. "/saved.txt")
  vim.cmd("write")
  repo.wait_for(function() return has_file("new8.txt") end, "the save trigger")
  config.options.auto_refresh.focus = true
end)

h.run_test("auto_refresh.save = false stops the save trigger", function()
  config.options.auto_refresh.save = false
  repo.write(dir, "new9.txt", { "hello" })
  local before = reloads
  edit(dir .. "/saved.txt")
  vim.cmd("write")
  settle()
  h.assert_equal(before, reloads)
  config.options.auto_refresh.save = true
end)

h.run_test("A PR review does not reload on its own", function()
  state.reset()
  state.set_repo_info("testowner", "testrepo", "github.com", "origin")
  state.set_pr(fixtures.mock_pr_data())
  state.set_local_checkout(false)
  local before = reloads
  vim.api.nvim_exec_autocmds("FocusGained", {})
  edit(dir .. "/saved.txt")
  vim.cmd("write")
  settle()
  h.assert_equal(before, reloads)
  state.reset()
end)

h.run_test("Closing the review removes the autocmds", function()
  gh_review.set_scope("uncommitted")
  h.assert_true(#vim.api.nvim_get_autocmds({ group = "GHReviewAutoRefresh" }) > 0)
  gh_review.close_silently()
  h.assert_false(pcall(vim.api.nvim_get_autocmds, { group = "GHReviewAutoRefresh" }))
end)

h.run_test("Config: auto_refresh merges and validates", function()
  config.reset()
  h.assert_true(config.options.auto_refresh.focus)
  h.assert_true(config.options.auto_refresh.save)
  config.setup({ auto_refresh = { save = false } })
  h.assert_false(config.options.auto_refresh.save)
  h.assert_true(config.options.auto_refresh.focus)

  config.reset()
  local warned = {}
  local notify = vim.notify
  vim.notify = function(msg) warned[#warned + 1] = msg end
  config.setup({ auto_refresh = { focus = "yes", bogus = true } })
  vim.notify = notify
  h.assert_equal(2, #warned)
  h.assert_true(config.options.auto_refresh.focus, "a rejected call changes nothing")
  config.reset()
end)

h.write_results("/tmp/gh_review_test_autorefresh.txt")
