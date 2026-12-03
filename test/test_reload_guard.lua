-- Tests for the reload guard: a write after undo has gone back past a reload
-- from disk asks first.

local h = require("test.helpers")
local repo = require("test.git_repo")
local config = require("gh_review.config")
local guard = require("gh_review.reload_guard")

config.setup(h.classic({ turn = { watch = false } }))
vim.o.autoread = true
vim.o.undoreload = 10000

-- Prompts the guard showed, and the answer it gets.
local prompts = {}
local answer = false
guard.confirm = function(message)
  prompts[#prompts + 1] = message
  return answer
end

local mtime = os.time()

-- Rewrite the file outside Neovim with a newer mtime, as an agent would.
local function agent_writes(path, lines)
  vim.fn.writefile(lines, path)
  mtime = mtime + 10
  vim.uv.fs_utime(path, mtime, mtime)
end

-- A fresh temp file opened in a marked buffer.
local function open_marked(lines)
  local path = vim.fn.tempname() .. ".txt"
  vim.fn.writefile(lines, path)
  mtime = mtime + 10
  vim.uv.fs_utime(path, mtime, mtime)
  vim.cmd("edit " .. vim.fn.fnameescape(path))
  local bufnr = vim.api.nvim_get_current_buf()
  guard.mark(bufnr)
  return path, bufnr
end

-- One undo step per call, as typed changes are (a script's changes would
-- otherwise join into one undo block, together with a reload before them).
local function edit_line(n, text)
  vim.o.undolevels = vim.o.undolevels
  vim.api.nvim_buf_set_lines(0, n - 1, n, false, { text })
end

local function disk(path)
  return table.concat(vim.fn.readfile(path), "\n")
end

-- :write, returning the error message when it was aborted.
local function write()
  local ok, err = pcall(vim.cmd, "silent write")
  return not ok and tostring(err) or nil
end

local function reset()
  prompts = {}
  answer = false
  config.setup(h.classic({ turn = { watch = false } }))
end

h.run_test("A reload from disk is recorded with its undo state", function()
  reset()
  local path, bufnr = open_marked({ "one", "two" })
  h.assert_equal(nil, guard.last_reload(bufnr), "the first read is not a reload")
  agent_writes(path, { "one", "two", "agent" })
  vim.cmd("checktime")
  h.assert_equal("one\ntwo\nagent", table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\n"))
  local reload = guard.last_reload(bufnr)
  h.assert_true(reload ~= nil)
  h.assert_equal(vim.fn.undotree().seq_cur, reload.seq)
end)

h.run_test("Undo past a reload, then write: asks; cancel leaves the file alone", function()
  reset()
  local path, bufnr = open_marked({ "one", "two" })
  edit_line(1, "ONE")
  write()
  agent_writes(path, { "ONE", "two", "agent" })
  vim.cmd("checktime")
  vim.cmd("silent undo")
  h.assert_equal("ONE\ntwo", table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\n"))
  local err = write()
  h.assert_equal(1, #prompts)
  h.assert_match("this write undoes changes reloaded from disk at %d+:%d%d [AP]M%. Write anyway%?", prompts[1])
  h.assert_match("%.txt: ", prompts[1], "names the file")
  h.assert_match("write cancelled", err or "", "the write is aborted")
  h.assert_equal("ONE\ntwo\nagent", disk(path), "disk untouched")
end)

h.run_test("Confirming writes and sets a new baseline", function()
  reset()
  answer = true
  local path, bufnr = open_marked({ "one", "two" })
  agent_writes(path, { "one", "two", "agent" })
  vim.cmd("checktime")
  vim.cmd("silent undo")
  h.assert_equal(nil, write())
  h.assert_equal(1, #prompts)
  h.assert_equal("one\ntwo", disk(path), "written")
  h.assert_equal(nil, guard.last_reload(bufnr), "the reload is no longer a trap")
  edit_line(1, "x")
  h.assert_equal(nil, write())
  h.assert_equal(1, #prompts, "no prompt for the next write")
end)

h.run_test("Undo past a reload then a new edit (another branch): asks", function()
  reset()
  local path = open_marked({ "one", "two" })
  edit_line(1, "ONE")
  write()
  agent_writes(path, { "ONE", "two", "agent" })
  vim.cmd("checktime")
  vim.cmd("silent undo")
  edit_line(2, "TWO")
  h.assert_true(vim.fn.undotree().seq_cur > guard.last_reload(vim.api.nvim_get_current_buf()).seq,
    "a later seq, so seq numbers alone would say fine")
  write()
  h.assert_equal(1, #prompts)
  h.assert_equal("ONE\ntwo\nagent", disk(path))
end)

h.run_test("Edits after a reload, undo and redo among them: no prompt", function()
  reset()
  local path = open_marked({ "one", "two" })
  agent_writes(path, { "one", "two", "agent" })
  vim.cmd("checktime")
  edit_line(1, "A")
  edit_line(2, "B")
  vim.cmd("silent undo")
  h.assert_equal(nil, write())
  vim.cmd("silent undo")
  vim.cmd("silent redo")
  vim.cmd("silent redo")
  h.assert_equal(nil, write())
  -- Back to the reloaded state itself, and a new branch from it.
  vim.cmd("silent undo")
  vim.cmd("silent undo")
  edit_line(3, "C")
  h.assert_equal(nil, write())
  h.assert_equal(0, #prompts)
  h.assert_equal("one\ntwo\nC", disk(path))
end)

h.run_test("Undo past a reload then redo back over it: no prompt", function()
  reset()
  local path = open_marked({ "one", "two" })
  edit_line(1, "ONE")
  write()
  agent_writes(path, { "ONE", "two", "agent" })
  vim.cmd("checktime")
  vim.cmd("silent undo")
  vim.cmd("silent redo")
  h.assert_equal(nil, write())
  h.assert_equal(0, #prompts)
  h.assert_equal("ONE\ntwo\nagent", disk(path))
end)

h.run_test("No reload at all: undo to the first read and write without asking", function()
  reset()
  local path = open_marked({ "one", "two" })
  edit_line(1, "ONE")
  write()
  vim.cmd("silent undo")
  h.assert_equal(nil, write())
  h.assert_equal(0, #prompts)
  h.assert_equal("one\ntwo", disk(path))
end)

h.run_test("The latest of several reloads is the one guarded; :e! counts as a reload", function()
  reset()
  local path, bufnr = open_marked({ "one" })
  agent_writes(path, { "one", "agent 1" })
  vim.cmd("checktime")
  agent_writes(path, { "one", "agent 2" })
  vim.cmd("edit!")
  h.assert_equal(vim.fn.undotree().seq_cur, guard.last_reload(bufnr).seq)
  vim.cmd("silent undo")
  write()
  h.assert_equal(1, #prompts, "undoing the :e! reload is guarded")
  h.assert_equal("one\nagent 2", disk(path))
end)

h.run_test(":wa aborts the guarded buffer's write", function()
  reset()
  local path = open_marked({ "one" })
  agent_writes(path, { "one", "agent" })
  vim.cmd("checktime")
  vim.cmd("silent undo")
  local ok = pcall(vim.cmd, "silent wall")
  h.assert_false(ok, ":wa reports the cancelled write")
  h.assert_equal(1, #prompts)
  h.assert_equal("one\nagent", disk(path))
end)

h.run_test("A typed :w is aborted (not only one run from Lua)", function()
  reset()
  local path = open_marked({ "one" })
  agent_writes(path, { "one", "agent" })
  vim.cmd("checktime")
  vim.cmd("silent undo")
  vim.api.nvim_feedkeys(vim.keycode(":w<CR>"), "xt", false)
  h.assert_equal(1, #prompts)
  h.assert_equal("one\nagent", disk(path))
  h.assert_true(vim.bo.modified, "the buffer still holds the unwritten text")
end)

h.run_test("A <cmd>w<cr> mapping (LazyVim's <C-s>) is aborted too", function()
  reset()
  local path = open_marked({ "one" })
  agent_writes(path, { "one", "agent" })
  vim.cmd("checktime")
  vim.cmd("silent undo")
  vim.keymap.set("n", "<F2>", "<cmd>w<cr><esc>", { buffer = 0 })
  pcall(vim.api.nvim_feedkeys, vim.keycode("<F2>"), "x", false)
  h.assert_equal(1, #prompts)
  h.assert_equal("one\nagent", disk(path))
end)

h.run_test("reload_guard = false: no prompt", function()
  reset()
  config.setup(h.classic({ turn = { watch = false }, reload_guard = false }))
  local path = open_marked({ "one" })
  agent_writes(path, { "one", "agent" })
  vim.cmd("checktime")
  vim.cmd("silent undo")
  h.assert_equal(nil, write())
  h.assert_equal(0, #prompts)
  h.assert_equal("one", disk(path))
end)

h.run_test("reload_guard is validated", function()
  local notify = vim.notify
  local said
  vim.notify = function(msg) said = msg end
  config.setup({ reload_guard = "yes" })
  vim.notify = notify
  h.assert_match("reload_guard must be a boolean", said or "")
  h.assert_true(config.options.reload_guard == true or config.options.reload_guard == false)
end)

h.run_test("Unmarked buffers are left alone", function()
  reset()
  local path = vim.fn.tempname() .. ".txt"
  vim.fn.writefile({ "one" }, path)
  vim.cmd("edit " .. vim.fn.fnameescape(path))
  agent_writes(path, { "one", "agent" })
  vim.cmd("checktime")
  vim.cmd("silent undo")
  h.assert_equal(nil, write())
  h.assert_equal(0, #prompts)
end)

h.run_test("A review's head buffer is marked, in both views, and stays marked after the review closes", function()
  reset()
  local gh_review = require("gh_review")
  local state = require("gh_review.state")
  local diff = require("gh_review.diff")
  local dir = repo.feature_repo()
  vim.cmd.cd(dir)
  gh_review.open("branch main")
  diff.open("a.txt")
  repo.wait_for(function() return state.get_left_bufnr() ~= -1 end, "the split diff")
  local head = state.get_right_bufnr()
  h.assert_true(guard.is_marked(head), "split view")
  h.assert_false(guard.is_marked(state.get_left_bufnr()), "the base buffer is not a file")
  config.options.diff_view = "unified"
  diff.open("e.txt")
  repo.wait_for(function()
    return state.get_right_bufnr() ~= -1 and vim.api.nvim_buf_get_name(state.get_right_bufnr()):find("e.txt", 1, true)
  end, "the unified view")
  h.assert_true(guard.is_marked(state.get_right_bufnr()), "unified view")
  gh_review.close()
  h.assert_true(guard.is_marked(head), "the undo trap outlives the review")
end)

h.write_results("/tmp/gh_review_test_reload_guard.txt")
