-- Tests for configuration: defaults, merging, validation.

local h = require("test.helpers")
local config = require("gh_review.config")

-- Capture vim.notify output while running fn.
local function capture_notify(fn)
  local original = vim.notify
  local messages = {}
  vim.notify = function(msg) messages[#messages + 1] = msg end
  local ok, err = pcall(fn)
  vim.notify = original
  if not ok then error(err, 0) end
  return messages
end

h.run_test("Config: defaults are present and correctly shaped", function()
  config.reset()
  h.assert_true(config.options.fold.enabled, "fold enabled by default")
  h.assert_equal(0, config.options.fold.level, "fold level 0 by default")
  h.assert_equal("gt", config.options.keymaps.diff.thread_open)
  h.assert_equal("K", config.options.keymaps.diff.preview)
  h.assert_equal("<CR>", config.options.keymaps.files.open)
  h.assert_equal("v", config.options.keymaps.files.toggle_viewed)
  h.assert_equal("<C-s>", config.options.keymaps.thread.submit)
  h.assert_equal("<C-q>", config.options.keymaps.thread.close_insert)
end)

h.run_test("Config: partial override preserves untouched defaults", function()
  config.reset()
  config.setup({ keymaps = { diff = { thread_open = "<leader>gt" } } })
  h.assert_equal("<leader>gt", config.options.keymaps.diff.thread_open, "overridden")
  h.assert_equal("gc", config.options.keymaps.diff.comment, "sibling default kept")
  h.assert_equal("<CR>", config.options.keymaps.files.open, "other surface kept")
  h.assert_true(config.options.fold.enabled, "fold defaults kept")
  config.reset()
end)

h.run_test("Config: false disables a single mapping", function()
  config.reset()
  config.setup({ keymaps = { diff = { preview = false } } })
  h.assert_false(config.options.keymaps.diff.preview, "preview disabled")
  h.assert_equal("gt", config.options.keymaps.diff.thread_open, "siblings intact")
  config.reset()
end)

h.run_test("Config: fold = false normalizes to enabled = false", function()
  config.reset()
  config.setup({ fold = false })
  h.assert_false(config.options.fold.enabled, "fold disabled via shorthand")
  h.assert_equal(0, config.options.fold.level, "level still filled from defaults")
  config.reset()
end)

h.run_test("Config: fold level is configurable", function()
  config.reset()
  config.setup({ fold = { level = 99 } })
  h.assert_true(config.options.fold.enabled, "enabled stays true")
  h.assert_equal(99, config.options.fold.level, "level overridden")
  config.reset()
end)

h.run_test("Config: line_numbers defaults to relative and takes relative, absolute, or false", function()
  config.reset()
  h.assert_equal("relative", config.options.line_numbers)
  config.setup({ line_numbers = "absolute" })
  h.assert_equal("absolute", config.options.line_numbers)
  config.setup({ line_numbers = false })
  h.assert_false(config.options.line_numbers)
  for _, bad in ipairs({ true, "yes" }) do
    config.reset()
    local msgs = capture_notify(function() config.setup({ line_numbers = bad }) end)
    h.assert_true(#msgs > 0, "should warn for " .. tostring(bad))
    h.assert_match('line_numbers must be "relative", "absolute", or false', msgs[1])
    h.assert_equal("relative", config.options.line_numbers, "config unchanged")
  end
  config.reset()
end)

h.run_test("Config: unknown surface warns and leaves config unchanged", function()
  config.reset()
  local msgs = capture_notify(function()
    config.setup({ keymaps = { difff = { thread_open = "x" } } })
  end)
  h.assert_true(#msgs > 0, "should warn")
  h.assert_match("difff", msgs[1], "warning names the offending surface")
  h.assert_equal("gt", config.options.keymaps.diff.thread_open, "config unchanged")
  config.reset()
end)

h.run_test("Config: unknown action warns and leaves config unchanged", function()
  config.reset()
  local msgs = capture_notify(function()
    config.setup({ keymaps = { diff = { thread = "x", preview = false } } })
  end)
  h.assert_true(#msgs > 0, "should warn")
  h.assert_match("thread", msgs[1], "warning names the offending action")
  h.assert_equal("K", config.options.keymaps.diff.preview,
    "whole call rejected, so the valid sibling is not applied either")
  config.reset()
end)

h.run_test("Config: bad value type warns and leaves config unchanged", function()
  config.reset()
  local msgs = capture_notify(function()
    config.setup({ keymaps = { diff = { thread_open = 42 } } })
  end)
  h.assert_true(#msgs > 0, "should warn")
  h.assert_equal("gt", config.options.keymaps.diff.thread_open, "config unchanged")
  config.reset()
end)

h.run_test("Config: unknown top-level key warns", function()
  config.reset()
  local msgs = capture_notify(function()
    config.setup({ keymapz = {} })
  end)
  h.assert_true(#msgs > 0, "should warn")
  h.assert_match("keymapz", msgs[1], "warning names the offending key")
  config.reset()
end)

h.run_test("Config: setup with no argument is a no-op", function()
  config.reset()
  config.setup()
  h.assert_equal("gt", config.options.keymaps.diff.thread_open)
  h.assert_true(config.options.fold.enabled)
  config.reset()
end)

h.run_test("Config: init exposes setup", function()
  config.reset()
  require("gh_review").setup({ fold = false })
  h.assert_false(config.options.fold.enabled, "init.setup delegates to config.setup")
  config.reset()
end)

-- Find a buffer-local mapping by mode and lhs. Returns the map table or nil.
local function mapped(bufnr, mode, lhs)
  for _, m in ipairs(vim.api.nvim_buf_get_keymap(bufnr, mode)) do
    if m.lhs == lhs then return m end
  end
  return nil
end

local function scratch()
  return vim.api.nvim_create_buf(false, true)
end

h.run_test("Keymaps: apply sets every declared mode", function()
  config.reset()
  local calls = {}
  local actions = {
    comment = {
      { "n", function() calls[#calls + 1] = "normal" end, "New comment" },
      { "x", function() calls[#calls + 1] = "visual" end, "New comment (range)" },
    },
  }
  local bufnr = scratch()
  config.setup({ keymaps = { diff = { comment = "gc" } } })
  config.apply_keymaps(bufnr, "diff", actions)

  local n = mapped(bufnr, "n", "gc")
  local x = mapped(bufnr, "x", "gc")
  h.assert_true(n ~= nil, "normal mode mapping set")
  h.assert_true(x ~= nil, "visual mode mapping set")
  h.assert_equal("New comment", n.desc, "normal desc preserved")
  h.assert_equal("New comment (range)", x.desc, "visual desc preserved")

  n.callback()
  x.callback()
  h.assert_equal("normal", calls[1], "normal mode got its own handler")
  h.assert_equal("visual", calls[2], "visual mode got a different handler")

  vim.api.nvim_buf_delete(bufnr, { force = true })
  config.reset()
end)

h.run_test("Keymaps: false drops the mapping entirely", function()
  config.reset()
  local actions = {
    preview = { { "n", function() end, "Preview thread" } },
  }
  local bufnr = scratch()
  config.setup({ keymaps = { diff = { preview = false } } })
  config.apply_keymaps(bufnr, "diff", actions)

  h.assert_true(mapped(bufnr, "n", "K") == nil, "K left free for LSP hover")

  vim.api.nvim_buf_delete(bufnr, { force = true })
  config.reset()
end)

h.run_test("Keymaps: remap applies at the new lhs and not the old", function()
  config.reset()
  local actions = {
    thread_open = { { "n", function() end, "Open review thread" } },
  }
  local bufnr = scratch()
  config.setup({ keymaps = { diff = { thread_open = "Z" } } })
  config.apply_keymaps(bufnr, "diff", actions)

  h.assert_true(mapped(bufnr, "n", "Z") ~= nil, "present at new lhs")
  h.assert_true(mapped(bufnr, "n", "gt") == nil, "absent at old lhs")

  vim.api.nvim_buf_delete(bufnr, { force = true })
  config.reset()
end)

h.run_test("Keymaps: clear removes exactly what apply set", function()
  config.reset()
  local actions = {
    comment = {
      { "n", function() end, "New comment" },
      { "x", function() end, "New comment (range)" },
    },
    thread_open = { { "n", function() end, "Open review thread" } },
    preview = { { "n", function() end, "Preview thread" } },
  }
  local bufnr = scratch()
  config.setup({ keymaps = { diff = { comment = "gc", thread_open = "Z", preview = false } } })
  config.apply_keymaps(bufnr, "diff", actions)

  h.assert_true(mapped(bufnr, "n", "gc") ~= nil, "applied before clear")
  h.assert_true(mapped(bufnr, "x", "gc") ~= nil, "applied before clear")
  h.assert_true(mapped(bufnr, "n", "Z") ~= nil, "applied before clear")

  config.clear_keymaps(bufnr, "diff", actions)

  h.assert_true(mapped(bufnr, "n", "gc") == nil, "normal mapping cleared")
  h.assert_true(mapped(bufnr, "x", "gc") == nil, "visual mapping cleared")
  h.assert_true(mapped(bufnr, "n", "Z") == nil, "remapped key cleared at its configured lhs")

  vim.api.nvim_buf_delete(bufnr, { force = true })
  config.reset()
end)

h.run_test("Keymaps: a list of keys binds every key, and clear removes every key", function()
  config.reset()
  local calls = 0
  local actions = { to_stack = { { "n", function() calls = calls + 1 end, "Show in stack view" } } }
  local bufnr = scratch()
  config.setup({ keymaps = { diff = { to_stack = { "gS", "<leader>rvs" } } } })
  h.assert_equal(vim.inspect({ "gS", "<leader>rvs" }), vim.inspect(config.options.keymaps.diff.to_stack))
  config.apply_keymaps(bufnr, "diff", actions)
  local first = mapped(bufnr, "n", "gS")
  local second
  for _, m in ipairs(vim.api.nvim_buf_get_keymap(bufnr, "n")) do
    if m.desc == "Show in stack view" and m.lhs ~= "gS" then second = m end
  end
  h.assert_true(first ~= nil, "gS bound")
  h.assert_true(second ~= nil, "<leader>rvs bound")
  first.callback()
  second.callback()
  h.assert_equal(2, calls, "both run the action")

  config.clear_keymaps(bufnr, "diff", actions)
  local left = 0
  for _, m in ipairs(vim.api.nvim_buf_get_keymap(bufnr, "n")) do
    if m.desc == "Show in stack view" then left = left + 1 end
  end
  h.assert_equal(0, left, "every key cleared")

  vim.api.nvim_buf_delete(bufnr, { force = true })
  config.reset()
end)

h.run_test("Config: an invalid list of keys warns and leaves config unchanged", function()
  for _, bad in ipairs({ {}, { "gS", 1 }, { "gS", false }, { lhs = "gS" } }) do
    config.reset()
    local msgs = capture_notify(function()
      config.setup({ keymaps = { diff = { to_stack = bad } } })
    end)
    h.assert_true(#msgs > 0, "should warn for " .. vim.inspect(bad))
    h.assert_match("must be a string, a non%-empty list of strings, or false", msgs[1])
    h.assert_equal("gS", config.options.keymaps.diff.to_stack, "config unchanged")
  end
  config.reset()
  local msgs = capture_notify(function() config.setup({ keymaps = { diff = { to_stack = { "gS", "gS" } } } }) end)
  h.assert_equal(0, #msgs, "duplicates are accepted")
  config.reset()
end)

h.run_test("Keymaps: clear on a buffer with nothing applied does not error", function()
  config.reset()
  local actions = { thread_open = { { "n", function() end, "Open review thread" } } }
  local bufnr = scratch()
  config.clear_keymaps(bufnr, "diff", actions)
  vim.api.nvim_buf_delete(bufnr, { force = true })
  config.reset()
end)

h.run_test("Folds: settings for the three configured modes", function()
  config.reset()
  local s = config.fold_settings()
  h.assert_true(s.foldenable, "default: folding on")
  h.assert_equal(0, s.foldlevel, "default: all folds closed")

  config.setup({ fold = { level = 99 } })
  s = config.fold_settings()
  h.assert_true(s.foldenable, "level override: folding still on")
  h.assert_equal(99, s.foldlevel, "level override applied")

  config.setup({ fold = false })
  s = config.fold_settings()
  h.assert_false(s.foldenable, "disabled: folding off")
  h.assert_true(s.foldlevel == nil, "disabled: foldlevel left untouched")

  config.reset()
end)

h.run_test("Folds: diffthis forces foldmethod, so foldenable is the real lever", function()
  config.reset()

  local lines = {}
  for i = 1, 40 do lines[i] = "line " .. i end
  local changed = vim.deepcopy(lines)
  changed[20] = "CHANGED"

  local function diff_pair()
    vim.cmd("tabnew")
    local left = vim.api.nvim_get_current_buf()
    vim.bo[left].buftype = "nofile"
    vim.api.nvim_buf_set_lines(left, 0, -1, false, lines)
    local lwin = vim.api.nvim_get_current_win()

    vim.cmd("vsplit")
    local right = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_set_current_buf(right)
    vim.api.nvim_buf_set_lines(right, 0, -1, false, changed)
    local rwin = vim.api.nvim_get_current_win()

    vim.api.nvim_set_current_win(lwin); vim.cmd("diffthis")
    vim.api.nvim_set_current_win(rwin); vim.cmd("diffthis")
    return rwin
  end

  local function apply(winid, s)
    vim.wo[winid].foldenable = s.foldenable
    if s.foldlevel ~= nil then vim.wo[winid].foldlevel = s.foldlevel end
  end

  -- Default: folds closed. Line 1 is far from the change at line 20.
  local rwin = diff_pair()
  h.assert_equal("diff", vim.wo[rwin].foldmethod, "diffthis forces foldmethod=diff")
  apply(rwin, config.fold_settings())
  h.assert_true(vim.fn.foldclosed(1) ~= -1, "default: line 1 sits in a closed fold")
  vim.cmd("tabclose!")

  -- Level 99: folds exist but are open.
  config.setup({ fold = { level = 99 } })
  rwin = diff_pair()
  apply(rwin, config.fold_settings())
  h.assert_equal(-1, vim.fn.foldclosed(1), "level 99: nothing closed")
  h.assert_equal("diff", vim.wo[rwin].foldmethod, "level 99: foldmethod untouched")
  vim.cmd("tabclose!")

  -- Disabled: nothing closed, and foldmethod is still diff because we never
  -- fight :diffthis for it.
  config.setup({ fold = false })
  rwin = diff_pair()
  apply(rwin, config.fold_settings())
  h.assert_equal(-1, vim.fn.foldclosed(1), "disabled: nothing closed")
  h.assert_false(vim.wo[rwin].foldenable, "disabled: foldenable off")
  vim.cmd("tabclose!")

  config.reset()
end)

h.run_test("Config: turn options merge and validate", function()
  config.reset()
  h.assert_true(config.options.turn.watch)
  h.assert_true(config.options.turn.refresh_on_end)

  config.setup({ turn = { watch = false } })
  h.assert_false(config.options.turn.watch)
  h.assert_true(config.options.turn.refresh_on_end, "unset key keeps its default")

  config.reset()
  local messages = capture_notify(function()
    config.setup({ turn = { watch = "yes", poll = true } })
  end)
  h.assert_equal(2, #messages)
  h.assert_true(config.options.turn.watch, "an invalid call is rejected whole")
end)

h.run_test("Config: scope and send keys are on in the files list, off in the diff", function()
  config.reset()
  h.assert_equal("S", config.options.keymaps.files.send)
  h.assert_equal("t", config.options.keymaps.files.scope_turn)
  h.assert_equal(false, config.options.keymaps.diff.send)
  config.setup({ keymaps = { diff = { send = "<leader>s" } } })
  h.assert_equal("<leader>s", config.options.keymaps.diff.send)
  config.reset()
end)

h.run_test("Config: stack and files-list options merge and validate", function()
  config.reset()
  h.assert_equal(3, config.options.stack.max_context_hops)
  h.assert_equal("auto", config.options.files_position)
  config.setup({ stack = { notes = false }, files_position = "left", files_size = { left = 60 } })
  h.assert_false(config.options.stack.notes)
  h.assert_true(config.options.stack.data_edges, "unset key keeps its default")
  h.assert_equal("left", config.options.files_position)
  h.assert_equal(60, config.options.files_size.left)
  h.assert_equal(12, config.options.files_size.bottom)

  config.reset()
  local messages = capture_notify(function()
    config.setup({ stack = { max_depth = "deep", bogus = 1 }, files_position = "right" })
  end)
  h.assert_equal(3, #messages)
  h.assert_equal(12, config.options.stack.max_depth, "an invalid call is rejected whole")
  config.reset()
end)

h.run_test("Config: commits.limit merges and validates", function()
  config.reset()
  h.assert_equal(100, config.options.commits.limit)
  h.assert_equal("c", config.options.keymaps.files.scope_commit)
  h.assert_equal(false, config.options.keymaps.diff.scope_commit)

  config.setup({ commits = { limit = 25 } })
  h.assert_equal(25, config.options.commits.limit)

  config.reset()
  for _, bad in ipairs({ { limit = "all" }, { limit = 0 }, { limit = 2.5 }, { limit = -3 }, { depth = 5 } }) do
    local messages = capture_notify(function() config.setup({ commits = bad }) end)
    h.assert_equal(1, #messages, vim.inspect(bad))
    h.assert_equal(100, config.options.commits.limit, "an invalid call is rejected whole")
  end
  local messages = capture_notify(function() config.setup({ commits = 50 }) end)
  h.assert_match("commits must be a table", messages[1])

  config.setup({ keymaps = { files = { scope_commit = "C" }, diff = { scope_commit = "<leader>c" } } })
  h.assert_equal("C", config.options.keymaps.files.scope_commit)
  h.assert_equal("<leader>c", config.options.keymaps.diff.scope_commit)
  config.reset()
end)

h.write_results("/tmp/gh_review_test_config.txt")
