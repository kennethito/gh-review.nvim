-- Tests for local viewed marks: a ticked file whose diff changes is unticked
-- and marked [~], the way GitHub unticks a PR file.

local h = require("test.helpers")
local repo = require("test.git_repo")
local state = require("gh_review.state")
local gh_review = require("gh_review")
local local_store = require("gh_review.local_store")
local config = require("gh_review.config")
local files = require("gh_review.files")
local autorefresh = require("gh_review.autorefresh")

-- The real herdr watcher must not run against the temp repo.
config.setup(h.classic({ turn = { watch = false } }))
autorefresh.delay = 40

-- feature vs main: a.txt modified, b.txt deleted, c.txt -> d.txt renamed,
-- e.txt added (untracked).
local dir = repo.feature_repo()
vim.cmd.cd(dir)

-- The files list row of `path` (flat layout: the row ends with the path).
local function row_of(path)
  for lnum, line in ipairs(vim.api.nvim_buf_get_lines(state.get_files_bufnr(), 0, -1, false)) do
    if line:find("^%[") and (line:sub(-#path - 2) == "  " .. path or line:find("  " .. path .. "  [", 1, true)) then
      return lnum, line
    end
  end
  return nil
end

local function toggle(path)
  local winid = vim.fn.bufwinid(state.get_files_bufnr())
  vim.fn.win_gotoid(winid)
  local lnum = row_of(path)
  assert(lnum, "no row for " .. path)
  vim.api.nvim_win_set_cursor(winid, { lnum, 0 })
  files.ACTIONS.toggle_viewed[1][2]()
end

local function box(path)
  local _, line = row_of(path)
  return line and line:sub(1, 3)
end

local function stored(path, key)
  return local_store.viewed(key or "branch")[path]
end

local function blob(spec)
  return repo.git(dir, { "rev-parse", spec })
end

local function file_blob(path)
  return repo.git(dir, { "hash-object", path })
end

local ZERO = string.rep("0", 40)

gh_review.open("branch main")

h.run_test("Ticking a file stores its diff's fingerprint: base and head blobs", function()
  for _, path in ipairs({ "a.txt", "b.txt", "d.txt", "e.txt" }) do toggle(path) end
  h.assert_equal(blob("main:a.txt") .. ":" .. file_blob("a.txt"), stored("a.txt"))
  h.assert_equal(blob("main:b.txt") .. ":" .. ZERO, stored("b.txt"), "deleted: no head blob")
  h.assert_equal(blob("main:c.txt") .. ":" .. file_blob("d.txt"), stored("d.txt"), "renamed: base is the old path")
  h.assert_equal(ZERO .. ":" .. file_blob("e.txt"), stored("e.txt"), "added: no base blob")
  h.assert_equal("[x]", box("a.txt"))
end)

h.run_test("A change to another file keeps the ticks", function()
  repo.write(dir, "f.txt", { "unrelated" })
  gh_review.reload_local()
  for _, path in ipairs({ "a.txt", "b.txt", "d.txt", "e.txt" }) do
    h.assert_true(state.is_file_checked(path), path)
    h.assert_false(state.is_changed_since_viewed(path), path)
  end
  h.assert_equal("[ ]", box("f.txt"))
end)

h.run_test("A changed file is unticked and marked [~] on an automatic reload", function()
  repo.write(dir, "a.txt", { "one", "TWO", "three", "FOUR", "five", "six" })
  gh_review.reload_local({ only_if_changed = true })
  h.assert_false(state.is_file_checked("a.txt"))
  h.assert_true(state.is_changed_since_viewed("a.txt"))
  h.assert_equal(nil, stored("a.txt"), "the mark is removed from the store")
  h.assert_equal("[~]", box("a.txt"))
  h.assert_true(state.is_file_checked("d.txt"), "the other ticks stay")
end)

h.run_test("The [~] mark survives later reloads and scope switches", function()
  gh_review.reload_local()
  h.assert_equal("[~]", box("a.txt"))
  gh_review.set_scope("uncommitted")
  h.assert_false(state.is_changed_since_viewed("a.txt"), "another scope has its own marks")
  gh_review.set_scope("branch", "main")
  h.assert_equal("[~]", box("a.txt"))
  gh_review.close()
  gh_review.open("branch main")
  h.assert_equal("[~]", box("a.txt"), "closing and reopening keeps it")
end)

h.run_test("Ticking again clears the mark and records the new diff", function()
  toggle("a.txt")
  h.assert_equal("[x]", box("a.txt"))
  h.assert_false(state.is_changed_since_viewed("a.txt"))
  h.assert_equal(blob("main:a.txt") .. ":" .. file_blob("a.txt"), stored("a.txt"))
  gh_review.reload_local()
  h.assert_true(state.is_file_checked("a.txt"), "the same diff stays ticked")
end)

h.run_test("Unticking by hand leaves no [~] mark", function()
  toggle("a.txt")
  h.assert_equal("[ ]", box("a.txt"))
  h.assert_equal(nil, stored("a.txt"))
  toggle("a.txt")
end)

h.run_test("Changing back to the ticked content does not tick again: the mark is gone", function()
  local before = vim.fn.readfile(dir .. "/a.txt")
  repo.write(dir, "a.txt", { "changed for a moment" })
  gh_review.reload_local()
  h.assert_equal("[~]", box("a.txt"))
  repo.write(dir, "a.txt", before)
  gh_review.reload_local()
  h.assert_false(state.is_file_checked("a.txt"))
  h.assert_equal("[~]", box("a.txt"), "still marked until ticked")
  toggle("a.txt")
end)

h.run_test("Deleted, renamed and added files are unticked when their diff changes", function()
  repo.write(dir, "b.txt", { "back again" })
  repo.write(dir, "d.txt", { "sea", "shells", "by", "the", "seashore" })
  repo.write(dir, "e.txt", { "new file", "grown" })
  gh_review.reload_local()
  for _, path in ipairs({ "b.txt", "d.txt", "e.txt" }) do
    h.assert_false(state.is_file_checked(path), path)
    h.assert_equal("[~]", box(path), path)
  end
  h.assert_true(state.is_file_checked("a.txt"))
end)

h.run_test("A file leaving the diff keeps its mark; back with the same diff, it is still viewed", function()
  toggle("e.txt")
  local content = vim.fn.readfile(dir .. "/e.txt")
  os.remove(dir .. "/e.txt")
  gh_review.reload_local()
  h.assert_equal(nil, row_of("e.txt"))
  h.assert_true(stored("e.txt") ~= nil)
  repo.write(dir, "e.txt", content)
  gh_review.reload_local()
  h.assert_equal("[x]", box("e.txt"))
end)

h.run_test("A legacy `true` mark stays viewed and takes the current fingerprint", function()
  local_store.set_viewed("branch", "f.txt", true)
  gh_review.reload_local()
  h.assert_true(state.is_file_checked("f.txt"))
  h.assert_equal(ZERO .. ":" .. file_blob("f.txt"), stored("f.txt"))
  local on_disk = vim.json.decode(table.concat(vim.fn.readfile(local_store.path_for(dir, "feature")), "\n"))
  h.assert_equal(stored("f.txt"), on_disk.viewed.branch["f.txt"], "the upgrade is saved")
end)

h.run_test("A moved branch base unticks the files whose base changed", function()
  toggle("d.txt")
  h.assert_true(state.is_file_checked("a.txt") and state.is_file_checked("d.txt"))
  -- main changes c.txt (d.txt on feature); merging it moves the merge base.
  repo.git(dir, { "stash", "-q", "-u" })
  repo.git(dir, { "checkout", "-q", "main" })
  repo.write(dir, "c.txt", { "SEA", "shells", "by", "the", "shore" })
  repo.git(dir, { "commit", "-q", "-am", "main moves" })
  repo.git(dir, { "checkout", "-q", "feature" })
  repo.git(dir, { "merge", "-q", "--no-edit", "main" })
  repo.git(dir, { "stash", "pop", "-q" })
  gh_review.reload_local()
  h.assert_equal(repo.git(dir, { "rev-parse", "main" }), state.get_merge_base_oid())
  h.assert_equal("[~]", box("d.txt"), "d.txt's base blob changed")
  h.assert_true(state.is_file_checked("a.txt"), "a.txt's diff did not change")
end)

h.run_test("An autorefresh (FocusGained) unticks a changed file", function()
  h.assert_true(state.is_file_checked("a.txt"))
  h.assert_equal("[x]", box("a.txt"))
  repo.write(dir, "a.txt", { "edited by the agent", "on focus" })
  vim.api.nvim_exec_autocmds("FocusGained", {})
  repo.wait_for(function() return state.is_changed_since_viewed("a.txt") end, "the reload")
  h.assert_equal("[~]", box("a.txt"))
end)

h.run_test("Folder rows: [x] when all are viewed, [~] when one changed since", function()
  repo.write(dir, "dir/x.txt", { "x" })
  repo.write(dir, "dir/y.txt", { "y" })
  gh_review.reload_local()
  toggle("dir/x.txt")
  toggle("dir/y.txt")
  config.options.files_view = "tree"
  files.rerender()
  local function folder_box()
    for _, line in ipairs(vim.api.nvim_buf_get_lines(state.get_files_bufnr(), 0, -1, false)) do
      if line:find("dir/  (2 files)", 1, true) then return line:sub(1, 3) end
    end
  end
  h.assert_equal("[x]", folder_box())
  repo.write(dir, "dir/x.txt", { "x", "changed" })
  gh_review.reload_local()
  h.assert_equal("[~]", folder_box())
  config.options.files_view = "flat"
  files.rerender()
end)

h.run_test("Commit scope marks never change, whatever the working tree does", function()
  gh_review.set_scope("commit", "HEAD~1")
  toggle("a.txt")
  local key = state.get_local_info().viewed_key
  local mark = stored("a.txt", key)
  h.assert_true(type(mark) == "string")
  repo.write(dir, "a.txt", { "working tree moves on" })
  gh_review.reload_local()
  h.assert_true(state.is_file_checked("a.txt"))
  h.assert_false(state.is_changed_since_viewed("a.txt"))
  h.assert_equal(mark, stored("a.txt", key))
end)

gh_review.close()
h.write_results("/tmp/gh_review_test_viewed.txt")
