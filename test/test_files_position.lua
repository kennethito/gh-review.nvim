-- Tests for the layout defaults and files_position = "auto".

local h = require("test.helpers")
local fixtures = require("test.fixtures")
local state = require("gh_review.state")
local config = require("gh_review.config")
local files = require("gh_review.files")

local function load_pr()
  state.reset()
  state.set_pr(fixtures.mock_pr_data())
  state.set_threads({})
  state.set_repo_info("test-owner", "test-repo")
end

-- Open the files list fresh, as a review opening would, at `columns` wide.
local function open_at(columns, opts)
  files.close()
  config.setup(opts or {})
  vim.o.columns = columns
  load_pr()
  files.open()
  return vim.fn.bufwinid(state.get_files_bufnr())
end

local function is_left(winid)
  return vim.wo[winid].winfixwidth and not vim.wo[winid].winfixheight
    and vim.api.nvim_win_get_width(winid) == config.options.files_size.left
end

local function is_bottom(winid)
  return vim.wo[winid].winfixheight and not vim.wo[winid].winfixwidth
    and vim.api.nvim_win_get_height(winid) == config.options.files_size.bottom
end

h.run_test("Defaults: unified diff, folder tree, auto position at 160 columns", function()
  config.reset()
  h.assert_equal("unified", config.options.diff_view)
  h.assert_equal("tree", config.options.files_view)
  h.assert_equal("auto", config.options.files_position)
  h.assert_equal(160, config.options.files_auto_width)
end)

h.run_test("auto puts the list on the left in a wide editor", function()
  local winid = open_at(200)
  h.assert_true(is_left(winid), "left at 200 columns")
  h.assert_equal("left", config.files_position())
  h.assert_equal("auto", config.options.files_position, "the option itself stays auto")
end)

h.run_test("auto puts the list at the bottom in a narrow editor", function()
  local winid = open_at(120)
  h.assert_true(is_bottom(winid), "bottom at 120 columns")
  h.assert_equal("bottom", config.files_position())
end)

h.run_test("auto is decided when the review opens, not on a resize", function()
  local winid = open_at(200)
  h.assert_true(is_left(winid))
  vim.o.columns = 120
  h.assert_equal("left", config.files_position(), "a narrower editor does not move it")
  files.close()
  files.open()
  h.assert_true(is_left(vim.fn.bufwinid(state.get_files_bufnr())), "reopening the list in the same review keeps it")
  -- Closing the review lets the next one decide again.
  config.forget_files_position()
  files.close()
  files.open()
  h.assert_true(is_bottom(vim.fn.bufwinid(state.get_files_bufnr())), "the next review decides afresh")
end)

h.run_test("files_auto_width sets the threshold", function()
  h.assert_true(is_left(open_at(120, { files_auto_width = 100 })), "left at 120 columns with a threshold of 100")
  h.assert_true(is_bottom(open_at(120, { files_auto_width = 121 })), "bottom at 120 with 121")
  h.assert_true(is_left(open_at(121, { files_auto_width = 121 })), "the threshold itself counts as wide")
end)

h.run_test("Fixed positions ignore the width", function()
  h.assert_true(is_bottom(open_at(200, { files_position = "bottom" })))
  h.assert_true(is_left(open_at(80, { files_position = "left" })))
end)

h.run_test("P after auto flips the list and fixes the choice for the session", function()
  local winid = open_at(200)
  h.assert_true(is_left(winid))
  files.toggle_position()
  h.assert_true(is_bottom(vim.fn.bufwinid(state.get_files_bufnr())))
  h.assert_equal("bottom", config.options.files_position)
  config.forget_files_position()
  files.close()
  files.open()
  h.assert_true(is_bottom(vim.fn.bufwinid(state.get_files_bufnr())), "a later review keeps the flipped choice")
  files.toggle_position()
  h.assert_true(is_left(vim.fn.bufwinid(state.get_files_bufnr())))
end)

h.run_test("files_position and files_auto_width are validated", function()
  local warnings = {}
  local notify = vim.notify
  vim.notify = function(msg) warnings[#warnings + 1] = msg end
  for _, bad in ipairs({
    { files_position = "top" },
    { files_auto_width = "wide" },
    { files_auto_width = 0 },
    { files_auto_width = 150.5 },
  }) do
    config.reset()
    config.setup(bad)
    h.assert_equal("auto", config.options.files_position, vim.inspect(bad) .. " is rejected whole")
    h.assert_equal(160, config.options.files_auto_width, vim.inspect(bad) .. " is rejected whole")
  end
  vim.notify = notify
  h.assert_equal(4, #warnings)
  h.assert_match('files_position must be "bottom", "left", or "auto"', warnings[1])
  h.assert_match("files_auto_width must be a positive whole number", warnings[2])

  config.setup({ files_position = "left", files_auto_width = 200 })
  h.assert_equal("left", config.options.files_position)
  h.assert_equal(200, config.options.files_auto_width)
  config.setup({ files_position = "auto" })
  h.assert_equal("auto", config.options.files_position)
end)

files.close()
config.reset()
h.write_results("/tmp/gh_review_test_files_position.txt")
