-- Guard against writing a review's real-file buffer after undo has walked back
-- past a reload from disk.
--
-- Neovim keeps each reload of a changed file ('autoread' via :checktime, or
-- :e!) as an undo step ('undoreload'). Undoing past one restores the text from
-- before the reload, and the file's mtime still matches the last read, so a
-- plain :w overwrites the reloaded changes (an agent's edits) without Vim's
-- "changed since reading" warning. Marked buffers record the undo state each
-- reload produced; a write whose current undo state does not descend from the
-- latest one asks first.
--
-- A mark lasts for the buffer's life: the undo history that sets the trap
-- outlives the review.

local config = require("gh_review.config")

local M = {}

local group = vim.api.nvim_create_augroup("gh_review_reload_guard", { clear = true })

-- bufnr -> { seq = undo state the latest reload produced, time = os.time() }
local reloads = {}
-- bufnr -> true for buffers being watched
local marked = {}

-- The prompt, replaceable in tests: returns true to write.
function M.confirm(message)
  return vim.fn.confirm(message, "&Write\n&Cancel", 2) == 1
end

-- The undo states from the root to `seq`, as a set (state 0, the text as
-- first read, is everyone's ancestor). Nil when `seq` is not in the tree.
-- An entry's `alt` list is an older branch that replaced it, so its states
-- hang off the entries before it in the enclosing list.
local function path_to(entries, seq, prefix)
  for i, entry in ipairs(entries) do
    if entry.alt then
      local before = vim.list_extend(vim.deepcopy(prefix), vim.tbl_map(function(e) return e.seq end,
        vim.list_slice(entries, 1, i - 1)))
      local found = path_to(entry.alt, seq, before)
      if found then return found end
    end
    if entry.seq == seq then
      local found = vim.deepcopy(prefix)
      for j = 1, i do found[#found + 1] = entries[j].seq end
      return found
    end
  end
  return nil
end

-- Whether undo state `ancestor` is on the way from the root to the buffer's
-- current state.
function M.is_ancestor(bufnr, ancestor)
  if ancestor == 0 then return true end
  local tree = vim.api.nvim_buf_call(bufnr, vim.fn.undotree)
  if tree.seq_cur == ancestor then return true end
  local path = path_to(tree.entries, tree.seq_cur, {})
  if not path then return false end
  for _, seq in ipairs(path) do
    if seq == ancestor then return true end
  end
  return false
end

local function clock(time)
  return (os.date("%I:%M %p", time):gsub("^0", ""))
end

local function on_reload(ev)
  local tree = vim.api.nvim_buf_call(ev.buf, vim.fn.undotree)
  reloads[ev.buf] = { seq = tree.seq_cur, time = os.time() }
end

-- Whether writing buffer `bufnr` may go ahead: asks when its current undo
-- state does not descend from the latest reload. Called from BufWritePre.
function M.allow_write(bufnr)
  if not config.options.reload_guard then return true end
  local reload = reloads[bufnr]
  if not reload or M.is_ancestor(bufnr, reload.seq) then return true end
  local name = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(bufnr), ":t")
  local message = string.format("%s: this write undoes changes reloaded from disk at %s. Write anyway?",
    name, clock(reload.time))
  if M.confirm(message) then
    -- The user chose this text: the reload is no longer a trap.
    reloads[bufnr] = nil
    return true
  end
  return false
end

-- Only a Vim script exception aborts a write from BufWritePre: an error from
-- a Lua callback is reported and the write goes ahead anyway (for a typed :w,
-- a <cmd>w<cr> mapping and :wa alike), so the check runs as a command.
local WRITE_PRE = "if !v:lua.require'gh_review.reload_guard'.allow_write(str2nr(expand('<abuf>')))"
  .. " | throw 'gh-review: write cancelled, it would undo changes reloaded from disk' | endif"

-- Watch a buffer the review shows as the real file. Cheap to call again.
function M.mark(bufnr)
  if marked[bufnr] or not vim.api.nvim_buf_is_valid(bufnr) then return end
  marked[bufnr] = true
  -- Every read after this one is a reload: :checktime with 'autoread', the
  -- review's own refresh, or :e!. (FileChangedShellPost follows only the
  -- first kind; BufReadPost fires for all.)
  vim.api.nvim_create_autocmd("BufReadPost", { group = group, buffer = bufnr, callback = on_reload })
  vim.api.nvim_create_autocmd("BufWritePre", { group = group, buffer = bufnr, command = WRITE_PRE })
  vim.api.nvim_create_autocmd("BufWipeout", {
    group = group,
    buffer = bufnr,
    callback = function(ev)
      marked[ev.buf] = nil
      reloads[ev.buf] = nil
    end,
  })
end

function M.is_marked(bufnr)
  return marked[bufnr] == true
end

-- The latest reload recorded for a buffer: { seq, time }, or nil.
function M.last_reload(bufnr)
  return reloads[bufnr]
end

return M
