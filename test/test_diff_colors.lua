-- Tests for the changed-word and changed-line colours: the derived highlight
-- groups, the unified view's word marks, and the split panes' 'winhighlight'.

local h = require("test.helpers")
local repo = require("test.git_repo")
local state = require("gh_review.state")
local config = require("gh_review.config")
local unified = require("gh_review.unified")
local gh_review = require("gh_review")
local diff = require("gh_review.diff")

local function bg(name)
  return vim.api.nvim_get_hl(0, { name = name, link = false }).bg
end

-- tokyonight-moon's colours.
local function tokyonight()
  vim.api.nvim_set_hl(0, "Normal", { fg = 0xc8d3f5, bg = 0x222436 })
  vim.api.nvim_set_hl(0, "DiffAdd", { bg = 0x2a4556 })
  vim.api.nvim_set_hl(0, "DiffDelete", { bg = 0x4b2a3d })
  vim.api.nvim_set_hl(0, "DiffText", { bg = 0x394b70 })
  vim.api.nvim_exec_autocmds("ColorScheme", {})
end

-- ------- Derived groups -------

h.run_test("Word colours: the line colour made 2.2 times as strong", function()
  tokyonight()
  h.assert_equal(0x346d7c, bg("GHReviewWordAdd"), "added words")
  h.assert_equal(0x7c3145, bg("GHReviewWordDelete"), "removed words")
  h.assert_true(vim.api.nvim_get_hl(0, { name = "GHReviewWordAdd" }).default, "a default the user can override")
end)

h.run_test("Word colours follow a colour scheme change", function()
  tokyonight()
  vim.api.nvim_set_hl(0, "DiffAdd", { bg = 0x204020 })
  vim.api.nvim_exec_autocmds("ColorScheme", {})
  -- 0x22 + (0x20 - 0x22) * 2.2, 0x24 + (0x40 - 0x24) * 2.2, 0x36 + (0x20 - 0x36) * 2.2
  h.assert_equal(0x1e6206, bg("GHReviewWordAdd"))
  tokyonight()
  h.assert_equal(0x346d7c, bg("GHReviewWordAdd"), "and back")
end)

h.run_test("Word colours clamp each channel", function()
  vim.api.nvim_set_hl(0, "Normal", { fg = 0x000000, bg = 0xf0f0f0 })
  vim.api.nvim_set_hl(0, "DiffDelete", { bg = 0xffd0d0 })
  vim.api.nvim_exec_autocmds("ColorScheme", {})
  h.assert_equal(0xffaaaa, bg("GHReviewWordDelete"))
  tokyonight()
end)

h.run_test("Word colours fall back to DiffText when the scheme has no backgrounds", function()
  vim.api.nvim_set_hl(0, "Normal", {})
  vim.api.nvim_exec_autocmds("ColorScheme", {})
  h.assert_equal("DiffText", vim.api.nvim_get_hl(0, { name = "GHReviewWordAdd" }).link)
  h.assert_equal("DiffText", vim.api.nvim_get_hl(0, { name = "GHReviewWordDelete" }).link)
  tokyonight()
  h.assert_equal(0x346d7c, bg("GHReviewWordAdd"), "colours again once the scheme has them")
end)

h.run_test("Line groups link to DiffAdd and DiffDelete", function()
  h.assert_equal("DiffAdd", vim.api.nvim_get_hl(0, { name = "GHReviewLineAdd" }).link)
  h.assert_equal("DiffDelete", vim.api.nvim_get_hl(0, { name = "GHReviewLineDelete" }).link)
end)

h.run_test("A user's own word and line colours survive a colour scheme change", function()
  vim.api.nvim_set_hl(0, "GHReviewWordAdd", { bg = 0x123456 })
  vim.api.nvim_set_hl(0, "GHReviewWordDelete", { link = "Search" })
  vim.api.nvim_set_hl(0, "GHReviewLineAdd", { bg = 0x654321 })
  tokyonight()
  h.assert_equal(0x123456, bg("GHReviewWordAdd"))
  h.assert_equal("Search", vim.api.nvim_get_hl(0, { name = "GHReviewWordDelete" }).link)
  h.assert_equal(0x654321, bg("GHReviewLineAdd"))
  for _, name in ipairs({ "GHReviewWordAdd", "GHReviewWordDelete", "GHReviewLineAdd" }) do
    vim.api.nvim_set_hl(0, name, {})
  end
  tokyonight()
  h.assert_equal(0x346d7c, bg("GHReviewWordAdd"), "derived again once the user's is cleared")
end)

-- ------- Unified view -------

h.run_test("Unified: changed words use the add and delete word groups", function()
  unified.inline = "word"
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "local amount = total + 2" })
  unified.render(buf, { "local count = total + 1" })
  local added, removed = {}, {}
  for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, unified.ns, 0, -1, { details = true })) do
    local d = m[4]
    if d.hl_group then added[#added + 1] = d.hl_group end
    for _, vl in ipairs(d.virt_lines or {}) do
      for _, chunk in ipairs(vl) do
        if vim.trim(chunk[1]) ~= "" and chunk[2] ~= "DiffDelete" then
          removed[#removed + 1] = vim.trim(chunk[1]) .. "=" .. chunk[2]
        end
      end
    end
  end
  vim.api.nvim_buf_delete(buf, { force = true })
  h.assert_equal("GHReviewWordAdd,GHReviewWordAdd", table.concat(added, ","), "amount and 2")
  h.assert_equal("count=GHReviewWordDelete,1=GHReviewWordDelete", table.concat(removed, ","))
end)

-- ------- Split view -------

config.setup({ turn = { watch = false }, diff_view = "split" })
local dir = repo.feature_repo()
vim.cmd.cd(dir)
gh_review.open("branch main")

local function open_split()
  diff.open("a.txt")
  repo.wait_for(function()
    local l = state.get_left_bufnr()
    return l ~= -1 and vim.fn.bufwinid(l) ~= -1 and vim.wo[vim.fn.bufwinid(l)].diff
  end, "the split view")
end

local function winhl(buf)
  return vim.wo[vim.fn.bufwinid(buf)].winhighlight
end

local function sorted(value)
  local items = vim.split(value, ",", { trimempty = true })
  table.sort(items)
  return table.concat(items, ",")
end

local head_win

h.run_test("Split: each pane maps the diff colours to its side", function()
  open_split()
  local right, left = state.get_right_bufnr(), state.get_left_bufnr()
  head_win = vim.fn.bufwinid(right)
  h.assert_equal("DiffChange:GHReviewLineAdd,DiffText:GHReviewWordAdd,DiffTextAdd:GHReviewWordAdd",
    sorted(winhl(right)), "head pane: new")
  h.assert_equal("DiffChange:GHReviewLineDelete,DiffText:GHReviewWordDelete,DiffTextAdd:GHReviewWordDelete",
    sorted(winhl(left)), "base pane: old")
  h.assert_equal("", vim.api.nvim_get_option_value("winhighlight", { win = head_win, scope = "global" }),
    "window-local only, so other buffers opened there don't inherit it")
end)

h.run_test("Split: reopening the same file does not stack the mapping", function()
  open_split()
  h.assert_equal("DiffChange:GHReviewLineAdd,DiffText:GHReviewWordAdd,DiffTextAdd:GHReviewWordAdd",
    sorted(winhl(state.get_right_bufnr())))
end)

h.run_test("Split: closing the diff puts the head window's own value back", function()
  diff.close_diff()
  h.assert_true(vim.api.nvim_win_is_valid(head_win), "the real file's window stays")
  h.assert_equal("", vim.wo[head_win].winhighlight)
end)

h.run_test("Split: the window's own winhighlight entries survive and come back", function()
  vim.api.nvim_set_option_value("winhighlight", "Search:IncSearch,DiffText:Visual", { win = head_win, scope = "local" })
  open_split()
  local right = state.get_right_bufnr()
  h.assert_equal(head_win, vim.fn.bufwinid(right), "the same window is reused")
  h.assert_equal("DiffChange:GHReviewLineAdd,DiffText:Visual,DiffTextAdd:GHReviewWordAdd,Search:IncSearch",
    sorted(winhl(right)), "the user's DiffText entry wins")
  diff.close_diff()
  h.assert_equal("Search:IncSearch,DiffText:Visual", vim.wo[head_win].winhighlight, "restored exactly")
  vim.api.nvim_set_option_value("winhighlight", "Search:IncSearch", { win = head_win, scope = "local" })
end)

h.run_test("Split: toggling to unified takes the mapping off", function()
  open_split()
  local right = state.get_right_bufnr()
  vim.fn.win_gotoid(vim.fn.bufwinid(right))
  vim.api.nvim_feedkeys("gu", "mx", false)
  repo.wait_for(function()
    local r = state.get_right_bufnr()
    return r ~= -1 and vim.b[r].gh_review_unified_hunks ~= nil
  end, "the unified view")
  h.assert_equal("Search:IncSearch", winhl(state.get_right_bufnr()))
  vim.api.nvim_feedkeys("gu", "mx", false)
  repo.wait_for(function() return vim.fn.bufwinid(state.get_left_bufnr()) ~= -1 end, "the split view again")
  h.assert_match("DiffText:GHReviewWordAdd", winhl(state.get_right_bufnr()), "and back on in split")
  diff.close_diff()
  h.assert_equal("Search:IncSearch", vim.wo[head_win].winhighlight)
end)

h.run_test("Split: a buffer that left the head pane by a jump comes back without the mapping", function()
  config.setup({ turn = { watch = false }, diff_view = "split", diff_follow = false })
  open_split()
  local a_buf = state.get_right_bufnr()
  local other = vim.fn.tempname()
  vim.fn.writefile({ "elsewhere" }, other)
  vim.fn.win_gotoid(head_win)
  -- Vim saves the window's options with a.txt as it leaves, mapping included.
  vim.cmd("edit " .. vim.fn.fnameescape(other))
  diff.close_diff()
  vim.fn.win_gotoid(head_win)
  vim.cmd("buffer " .. a_buf)
  h.assert_equal("Search:IncSearch", vim.wo[head_win].winhighlight)
  config.setup({ turn = { watch = false }, diff_view = "split" })
end)

h.run_test("Split: a scope switch takes the mapping off", function()
  open_split()
  gh_review.set_scope("uncommitted")
  h.assert_equal("Search:IncSearch", vim.wo[head_win].winhighlight)
end)

h.write_results("/tmp/gh_review_test_diff_colors.txt")
