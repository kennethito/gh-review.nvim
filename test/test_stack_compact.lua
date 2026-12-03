-- Tests for the stack view's compact rows: short module names, the file only
-- when it changes, the arity in place of parameters, the keys that switch
-- them, and the winbar that shows the full name.

local h = require("test.helpers")
local repo = require("test.git_repo")
local state = require("gh_review.state")
local gh_review = require("gh_review")
local files = require("gh_review.files")
local view = require("gh_review.stack.view")
local rows_mod = require("gh_review.stack.rows")
local config = require("gh_review.config")

-- Parameters shown: the tests below switch them off with `a`.
config.setup(h.classic({ turn = { watch = false }, stack = { params = true } }))

local function node(module, name, params, path, line, extra)
  return vim.tbl_extend("force", { key = module .. "." .. name, kind = "def", module = module, name = name,
    params = params, max_arity = #params, min_arity = #params, status = "context", path = path, line = line },
    extra or {})
end

-- Rows drawn from a hand-made stack, without a review.
local function render(rows)
  local result = { groups = { { primary = true, roots = { rows[1].node } } }, changed = {}, stats = { ms = 0 },
    nodes = {}, callers = {}, callees = {} }
  local lines, items = view.render({ result = result, rows = rows })
  return vim.list_slice(lines, 3), vim.list_slice(items, 3)
end

local Q = "Data.Action.Assistant.Quota"
local quota_ex = "lib/data/action/assistant/quota.ex"
local charge = node(Q, "charge", { "user_id", "turn" }, quota_ex, 75)
local credits = node(Q, "credits", { "user_id", "opts \\\\ []" }, quota_ex, 95, { min_arity = 1 })
local window = node(Q, "window", { "{start_ms, end_…, rows}" }, quota_ex, 120)
local thread = node("Data.Action.Assistant.Thread", "load", { "id" }, "lib/data/action/assistant/thread.ex", 10)
local schema = node("Schema.Thread", "changeset", { "t", "attrs" }, "lib/schema/thread.ex", 5)
local chat = node("Chat", "run", { "msg" }, "lib/chat.ex", 3)

local function shape()
  return {
    { kind = "group", depth = 0, node = chat, roots = { chat }, group = 1 },
    { kind = "frame", depth = 1, node = charge },
    { kind = "frame", depth = 2, node = credits },
    { kind = "frame", depth = 2, node = window },
    { kind = "frame", depth = 2, node = thread },
    { kind = "frame", depth = 3, node = schema },
    { kind = "frame", depth = 3, node = credits, ref = true },
    { kind = "section", title = "Removed" },
    { kind = "frame", depth = 0, node = node(Q, "old", { "x" }, quota_ex, 200, { status = "deleted" }) },
    { kind = "frame", depth = 0, node = node(Q, "older", { "x" }, quota_ex, 210, { status = "deleted" }) },
  }
end

h.run_test("Short names: the shortest unique suffix, longer where a last segment collides", function()
  local short = rows_mod.short_modules({ Q, "Data.Action.Assistant.Thread", "Schema.Thread", "Chat",
    "Data.Action.Message.Create", Q })
  h.assert_equal("Quota", short[Q])
  h.assert_equal("Assistant.Thread", short["Data.Action.Assistant.Thread"])
  h.assert_equal("Schema.Thread", short["Schema.Thread"])
  h.assert_equal("Chat", short.Chat, "no dots: as it is")
  h.assert_equal("Create", short["Data.Action.Message.Create"])
  -- A module that is another's whole suffix keeps its name; the other grows.
  short = rows_mod.short_modules({ "Thread", "Schema.Thread" })
  h.assert_equal("Thread", short.Thread)
  h.assert_equal("Schema.Thread", short["Schema.Thread"])
end)

h.run_test("Compact rows: short modules, and the file only when it changes", function()
  view.set_display({ compact = true, params = true })
  local lines = render(shape())
  h.assert_equal(table.concat({
    "  Chat.run(msg)  chat.ex:3",
    "  └─ Quota.charge(user_id, turn)  quota.ex:75",
    "     ├─ Quota.credits(user_id, opts \\\\ [])  :95",
    "     ├─ Quota.window({start_ms, end_…, rows})  :120",
    "     └─ Assistant.Thread.load(id)  thread.ex:10",
    "        ├─ Schema.Thread.changeset(t, attrs)  thread.ex:5",
    "        └─ ↪ Quota.credits(user_id, opts \\\\ [])  quota.ex:95",
    "── Removed ──",
    "- Quota.old(x)  quota.ex:200",
    "- Quota.older(x)  :210",
  }, "\n"), table.concat(lines, "\n"))
end)

h.run_test("Same-named files in different folders are not elided", function()
  -- thread.ex then thread.ex above is a different file: the path decides, not the name.
  local lines = render(shape())
  h.assert_match("changeset%(t, attrs%)  thread%.ex:5", lines[6])
end)

h.run_test("Parameters hidden: the arity, a default and a destructured parameter counting once", function()
  view.set_display({ compact = true, params = false })
  local lines = render(shape())
  h.assert_match("Quota%.charge/2  quota%.ex:75", lines[2])
  h.assert_match("Quota%.credits/2  :95", lines[3])
  h.assert_match("Quota%.window/1  :120", lines[4])
  h.assert_equal("Data.Action.Assistant.Quota.credits/2",
    rows_mod.frame_label(credits, { params = false }))
end)

h.run_test("Compact off: every row as before", function()
  view.set_display({ compact = false, params = true })
  local lines = render(shape())
  h.assert_equal("  └─ Data.Action.Assistant.Quota.charge(user_id, turn)  quota.ex:75", lines[2])
  h.assert_equal("     ├─ Data.Action.Assistant.Quota.credits(user_id, opts \\\\ [])  quota.ex:95", lines[3])
end)

h.run_test("Labels without a module or dots are left alone", function()
  view.set_display({ compact = true, params = true })
  local body = { key = "body", kind = "body", name = "module body of Web.Router", path = "lib/router.ex", line = 1,
    status = "context" }
  local lua_fn = node("core", "leaf", { "x" }, "lua/core.lua", 7)
  local lines = render({
    { kind = "group", depth = 0, node = body, roots = { body }, group = 1 },
    { kind = "frame", depth = 1, node = lua_fn },
  })
  h.assert_equal("  module body of Web.Router  router.ex:1", lines[1])
  h.assert_equal("  └─ core.leaf(x)  core.lua:7", lines[2])
end)

h.run_test("Config: compact on and params off by default, and validated", function()
  h.assert_equal(true, config.defaults.stack.compact)
  h.assert_equal(false, config.defaults.stack.params)
  h.assert_equal("a", config.defaults.keymaps.files.toggle_params)
  h.assert_equal("C", config.defaults.keymaps.files.toggle_compact)
  local warned = {}
  local notify = vim.notify
  vim.notify = function(msg) warned[#warned + 1] = msg end
  config.setup(h.classic({ turn = { watch = false }, stack = { compact = "yes" } }))
  vim.notify = notify
  h.assert_match("stack%.compact must be a boolean", table.concat(warned, "\n"))
  config.setup(h.classic({ turn = { watch = false }, stack = { params = false } }))
  view.set_display(nil)
  h.assert_equal(false, view.display().params, "the display starts from the config")
  h.assert_equal(true, view.display().compact)
  config.setup(h.classic({ turn = { watch = false }, stack = { params = true } }))
  view.set_display(nil)
end)

-- ------- In the files list, against the Lua stack fixture -------

local dir = repo.stack_repo()
vim.cmd.cd(dir)
gh_review.open("branch main")

local function press(keys)
  vim.fn.win_gotoid(vim.fn.bufwinid(state.get_files_bufnr()))
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), "mx", false)
end

local function files_win() return vim.fn.bufwinid(state.get_files_bufnr()) end

local function line_matching(pattern)
  for i, text in ipairs(vim.api.nvim_buf_get_lines(state.get_files_bufnr(), 0, -1, false)) do
    if text:find(pattern) then return i end
  end
  error("no line matching " .. pattern, 2)
end

press("s")
repo.wait_for(function() return view.result() ~= nil end, "the stack build")

h.run_test("The winbar shows the full name of the row under the cursor", function()
  local lnum = line_matching("core%.leaf%(x%)  :7")
  vim.api.nvim_win_set_cursor(files_win(), { lnum, 0 })
  vim.api.nvim_exec_autocmds("CursorMoved", { buffer = state.get_files_bufnr() })
  h.assert_equal(" app.core.leaf(x)  lua/app/core.lua:7", vim.wo[files_win()].winbar)
  local header = line_matching("^── Removed")
  vim.api.nvim_win_set_cursor(files_win(), { header, 0 })
  vim.api.nvim_exec_autocmds("CursorMoved", { buffer = state.get_files_bufnr() })
  h.assert_equal(" ", vim.wo[files_win()].winbar, "a header row: blank, so the list does not jump")
end)

h.run_test("a and C switch parameters and compact rows, keeping the cursor on its row", function()
  local lnum = line_matching("core%.leaf%(x%)  :7")
  vim.api.nvim_win_set_cursor(files_win(), { lnum, 0 })
  press("a")
  h.assert_equal(lnum, vim.api.nvim_win_get_cursor(files_win())[1])
  h.assert_match("core%.leaf/1  :7", vim.api.nvim_get_current_line())
  press("C")
  h.assert_equal(lnum, vim.api.nvim_win_get_cursor(files_win())[1])
  h.assert_match("app%.core%.leaf/1  core%.lua:7", vim.api.nvim_get_current_line())
  h.assert_equal(" app.core.leaf(x)  lua/app/core.lua:7", vim.wo[files_win()].winbar, "still something hidden")
  press("a")
  h.assert_match("app%.core%.leaf%(x%)  core%.lua:7", vim.api.nvim_get_current_line())
  h.assert_equal("", vim.wo[files_win()].winbar, "nothing hidden: no winbar")
  press("C")
  h.assert_match("└─ core%.leaf%(x%)  :7$", vim.api.nvim_get_current_line())
  h.assert_match("a params · C compact", vim.api.nvim_buf_get_lines(state.get_files_bufnr(), 1, 2, false)[1])
end)

h.run_test("The choice lasts across the file list and back", function()
  press("a")
  press("s")
  h.assert_equal("files", files.mode())
  h.assert_equal("", vim.wo[files_win()].winbar, "no winbar in the file list")
  press("s")
  h.assert_match("core%.leaf/1", table.concat(vim.api.nvim_buf_get_lines(state.get_files_bufnr(), 0, -1, false), "\n"))
  press("a")
end)

h.run_test("The keys are in the help", function()
  local help = require("gh_review.help")
  local text = table.concat(help.lines(), "\n")
  h.assert_match("a +Stack view: parameters / arity", text)
  h.assert_match("C +Stack view: short module names", text)
end)

h.write_results("/tmp/gh_review_test_stack_compact.txt")
