-- Tests for the Lua API that leader maps outside the review's own windows
-- call: is_open, toggle (:GHReviewToggle) and jump_thread.

local h = require("test.helpers")
local repo = require("test.git_repo")
local state = require("gh_review.state")
local gh_review = require("gh_review")
local config = require("gh_review.config")
local files = require("gh_review.files")
local diff = require("gh_review.diff")
local local_store = require("gh_review.local_store")

config.setup(h.classic({ turn = { watch = false } }))
local dir = repo.feature_repo()
vim.cmd.cd(dir)

-- What print() said during fn.
local function printed(fn)
  local said = {}
  local real = print
  print = function(...) said[#said + 1] = table.concat(vim.tbl_map(tostring, { ... }), " ") end
  local ok, err = pcall(fn)
  print = real
  if not ok then error(err, 2) end
  return table.concat(said, "\n")
end

h.run_test("With no review open, is_open is false and toggles only say so", function()
  h.assert_false(gh_review.is_open())
  local before = config.options.files_view
  h.assert_match("No review open", printed(function() gh_review.toggle("tree") end))
  h.assert_equal(before, config.options.files_view, "nothing switched")
  h.assert_match("No review open", printed(function() gh_review.jump_thread(1) end))
  h.assert_equal(-1, state.get_files_bufnr(), "no files list opened")
end)

h.run_test(":GHReviewToggle is registered and completes its names", function()
  h.assert_true(vim.api.nvim_get_commands({}).GHReviewToggle ~= nil)
  h.assert_equal("view files stack tree position", table.concat(vim.fn.getcompletion("GHReviewToggle ", "cmdline"), " "))
end)

gh_review.open("branch main")
diff.open("a.txt")
repo.wait_for(function() return state.get_left_bufnr() ~= -1 end, "the diff to open")
local right_win = vim.fn.bufwinid(state.get_right_bufnr())

h.run_test("is_open is true once a review is open", function()
  h.assert_true(gh_review.is_open())
end)

h.run_test("Toggles work from the diff pane", function()
  vim.fn.win_gotoid(right_win)
  gh_review.toggle("tree")
  h.assert_equal("tree", config.options.files_view)
  vim.cmd("GHReviewToggle tree")
  h.assert_equal("flat", config.options.files_view)

  gh_review.toggle("position")
  h.assert_equal("left", config.files_position())
  gh_review.toggle("position")
  h.assert_equal("bottom", config.files_position())

  gh_review.toggle("files")
  h.assert_equal(-1, vim.fn.bufwinid(state.get_files_bufnr()), "files list hidden")
  vim.fn.win_gotoid(vim.fn.bufwinid(state.get_right_bufnr()))
  gh_review.toggle("stack")
  h.assert_true(vim.fn.bufwinid(state.get_files_bufnr()) ~= -1, "the stack view opens the list")
  h.assert_equal("stack", files.mode())
  gh_review.toggle("stack")
  h.assert_equal("files", files.mode())

  vim.fn.win_gotoid(vim.fn.bufwinid(state.get_right_bufnr()))
  local before = diff.view_mode()
  gh_review.toggle("view")
  h.assert_true(diff.view_mode() ~= before, "unified / side by side switched")
  gh_review.toggle("view")
  h.assert_equal(before, diff.view_mode())
end)

h.run_test("An unknown toggle is an error, not a no-op", function()
  local said
  local notify = vim.notify
  vim.notify = function(msg) said = msg end
  gh_review.toggle("sideways")
  vim.notify = notify
  h.assert_match("Unknown toggle sideways", said)
end)

h.run_test("jump_thread moves between threads in a diff pane, and says so elsewhere", function()
  local_store.add_thread({ path = "a.txt", line = 4, diffSide = "RIGHT", anchor = { "FOUR" } }, "look")
  gh_review.reload_local()
  repo.wait_for(function() return state.get_right_bufnr() ~= -1 and vim.fn.bufwinid(state.get_right_bufnr()) ~= -1 end,
    "the head pane")
  vim.fn.win_gotoid(vim.fn.bufwinid(state.get_right_bufnr()))
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  gh_review.jump_thread(1)
  h.assert_equal(4, vim.fn.line("."))
  gh_review.jump_thread(-1)
  h.assert_equal(4, vim.fn.line("."), "no thread above: stays")
  vim.fn.win_gotoid(vim.fn.bufwinid(state.get_files_bufnr()))
  h.assert_match("Not in a review diff", printed(function() gh_review.jump_thread(1) end))
end)

h.run_test("is_open is false again after closing", function()
  gh_review.close()
  h.assert_false(gh_review.is_open())
end)

h.write_results("/tmp/gh_review_test_review_api.txt")
