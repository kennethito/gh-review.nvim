-- Keep an open local review (uncommitted, branch, last turn) current without
-- pressing R: reload when Neovim regains focus, when you move into the review
-- from another window, and when a file in the repository is saved. A PR review
-- is never refreshed here, since that is a GitHub request, and neither is a
-- commit review, whose head is fixed in git (R re-reads the ref).

local state = require("gh_review.state")
local config = require("gh_review.config")

local M = {}

local GROUP = "GHReviewAutoRefresh"

-- Events within this long of the first one share a single reload.
M.delay = 500

local timer = nil      -- a reload is scheduled
local pending = false  -- a reload was due but the user was typing
local running = false  -- inside our own reload, whose window hops are not events
local was_review = true

local function is_review_buf(bufnr)
  if not vim.api.nvim_buf_is_valid(bufnr) then return false end
  return vim.api.nvim_buf_get_name(bufnr):match("^gh%-review://") ~= nil
    or vim.b[bufnr].gh_review_diff == true
end

-- Insert, replace and command-line mode are left alone: redrawing under the
-- user's hands is worse than a stale list.
local function busy()
  return vim.fn.mode():match("^[iRc]") ~= nil
end

local function run()
  timer = nil
  if not state.is_working_tree() then return end
  if busy() then
    pending = true
    return
  end
  pending = false
  running = true
  local ok, err = pcall(function()
    require("gh_review").reload_local({ only_if_changed = true })
  end)
  running = false
  was_review = is_review_buf(vim.api.nvim_get_current_buf())
  if not ok then
    vim.notify("[gh-review] auto refresh failed: " .. tostring(err), vim.log.levels.WARN)
  end
end

-- Ask for a reload; any number of requests inside the delay make one.
local function request()
  if timer or running or not state.is_working_tree() then return end
  timer = vim.defer_fn(run, M.delay)
end

local function in_repo(file)
  local root = state.get_local_info().root
  if not root or file == "" then return false end
  file = vim.uv.fs_realpath(file) or vim.fs.normalize(file)
  if file:sub(1, #root + 1) ~= root .. "/" then return false end
  -- Git's own files (COMMIT_EDITMSG and the like) are not review changes.
  local rel = file:sub(#root + 2)
  return rel ~= ".git" and rel:sub(1, 5) ~= ".git/"
end

-- Create the autocmds. Safe to call on every scope switch.
function M.start()
  local group = vim.api.nvim_create_augroup(GROUP, { clear = true })
  was_review = true

  vim.api.nvim_create_autocmd("FocusGained", {
    group = group,
    callback = function()
      if config.options.auto_refresh.focus then request() end
    end,
  })

  -- Terminals without focus reporting never send FocusGained, but coming back
  -- to the review from another window is the same moment. Only the step from a
  -- non-review window counts, so moving about inside the review stays quiet.
  vim.api.nvim_create_autocmd({ "WinEnter", "BufEnter" }, {
    group = group,
    callback = function(args)
      if running then return end
      local now = is_review_buf(args.buf)
      local entered = now and not was_review
      was_review = now
      if entered and config.options.auto_refresh.focus then request() end
    end,
  })

  vim.api.nvim_create_autocmd("BufWritePost", {
    group = group,
    callback = function(args)
      if config.options.auto_refresh.save and in_repo(args.file) then request() end
    end,
  })

  -- A reload that came due while typing runs once the user is out of it.
  vim.api.nvim_create_autocmd({ "InsertLeave", "CmdlineLeave" }, {
    group = group,
    callback = function()
      if pending then
        pending = false
        request()
      end
    end,
  })
end

function M.stop()
  pcall(vim.api.nvim_del_augroup_by_name, GROUP)
  if timer then
    -- defer_fn closes its timer when it fires, before our callback runs; a
    -- close in that gap would hit an already-closing handle.
    if not timer:is_closing() then
      timer:stop()
      timer:close()
    end
    timer = nil
  end
  pending = false
end

return M
