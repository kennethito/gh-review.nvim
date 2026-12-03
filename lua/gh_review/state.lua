-- PR state management.  Holds all data for the currently active review.

local url = require("gh_review.url")
local remotes = require("gh_review.remotes")

local M = {}

-- Namespace for extmarks (signs, virtual text)
M.ns = vim.api.nvim_create_namespace("gh_review")

-- Helper: get a value from a table, treating vim.NIL as nil.
local function get(t, key, default)
  if t == nil or t == vim.NIL then
    return default
  end
  local val = t[key]
  if val == nil or val == vim.NIL then
    return default
  end
  return val
end

M.get = get

-- PR metadata
local pr_id = ""
local pr_number = 0
local pr_title = ""
local pr_state = ""
local base_ref = ""
local base_oid = ""
local head_ref = ""
local head_oid = ""
local head_repo_owner = ""
local head_repo_name = ""
local merge_base_oid = ""

-- Repo info
local repo_owner = ""
local repo_name = ""
local repo_host = ""
-- The local remote that points at the repo, or "" if none does
local repo_remote = ""

-- Changed files: list of tables with path, additions, deletions, changeType
local changed_files = {}

-- Set of file paths marked as reviewed
local checked_files = {}

-- Local scopes: files unticked because their diff changed since they were
-- ticked, per review (root, branch, viewed marks) for the Neovim session (a
-- close or a trip to PR scope keeps them), until the file is ticked again or
-- leaves the diff. `changed_since_viewed` is
-- the loaded review's set.
local changed_since_viewed_by_review = {}
local changed_since_viewed = {}

-- Review threads indexed by id
local threads = {}

-- Pending review id (empty string if no active pending review)
local pending_review_id = ""

-- Buffer and window IDs
local files_bufnr = -1
local left_bufnr = -1
local right_bufnr = -1
local thread_bufnr = -1
local thread_winid = -1

-- Current diff file path
local diff_path = ""
local is_local_checkout = false

-- Review scope: "pr", or a local scope ("branch", "uncommitted", "turn") that
-- diffs the working tree against a git base with no PR behind it, or "commit",
-- which diffs one commit (or a range) read from git.
local scope = "pr"
-- Local scope details: the base as the user named it, the branch, repo root,
-- and the argument the scope was opened with (to reload it on refresh).
local local_info = {}

-- Window options (foldmethod/signcolumn/number) saved before a local-checkout
-- diff overrides them on the real file's window, so close_diff can restore them.
local saved_win_opts = nil

-- ------- Getters / Setters -------

function M.get_pr_id() return pr_id end
function M.get_pr_number() return pr_number end
function M.get_pr_title() return pr_title end
function M.get_pr_state() return pr_state end
function M.get_base_ref() return base_ref end
function M.get_base_oid() return base_oid end
function M.get_head_ref() return head_ref end
function M.get_head_oid() return head_oid end
function M.get_head_repo_owner() return head_repo_owner end
function M.get_head_repo_name() return head_repo_name end

function M.get_merge_base_oid() return merge_base_oid end
function M.set_merge_base_oid(oid) merge_base_oid = oid end

function M.get_owner() return repo_owner end
function M.get_name() return repo_name end
function M.get_host() return repo_host end
function M.get_remote() return repo_remote end

function M.get_changed_files() return changed_files end

function M.is_file_checked(path) return checked_files[path] or false end
function M.set_file_checked(path, checked)
  checked_files[path] = checked and true or nil
  if checked then changed_since_viewed[path] = nil end
end
function M.is_changed_since_viewed(path) return changed_since_viewed[path] or false end

function M.get_pending_review_id() return pending_review_id end
function M.set_pending_review_id(id) pending_review_id = id end
function M.is_review_active() return pending_review_id ~= "" end

-- Buffer/window accessors

function M.get_files_bufnr() return files_bufnr end
function M.set_files_bufnr(nr) files_bufnr = nr end

function M.get_left_bufnr() return left_bufnr end
function M.set_left_bufnr(nr) left_bufnr = nr end

function M.get_right_bufnr() return right_bufnr end
function M.set_right_bufnr(nr) right_bufnr = nr end

function M.get_thread_bufnr() return thread_bufnr end
function M.set_thread_bufnr(nr) thread_bufnr = nr end

function M.get_thread_winid() return thread_winid end
function M.set_thread_winid(id) thread_winid = id end

function M.get_diff_path() return diff_path end
function M.set_diff_path(path) diff_path = path end

function M.is_local_checkout() return is_local_checkout end
function M.set_local_checkout(val) is_local_checkout = val end

function M.get_saved_win_opts() return saved_win_opts end
function M.set_saved_win_opts(opts) saved_win_opts = opts end

function M.get_scope() return scope end
function M.is_local_mode() return scope ~= "pr" end
-- A local scope whose head is the working tree, which changes under the
-- review: the commit scope's head is fixed in git.
function M.is_working_tree() return scope ~= "pr" and scope ~= "commit" end
function M.get_local_info() return local_info end

-- Load a local scope. info: { scope, files, base_oid, base_label, branch, root, arg, viewed, tree,
-- viewed_key, head_oid, commit }
-- `tree` is the working-tree snapshot the files were read from.
-- `head_oid` and `commit` (see local_git.resolve_commit) are given only by the
-- commit scope, whose head is read from git instead of the working tree.
-- `viewed_key` names the viewed marks in the store (the scope when absent).
-- `changed_since_viewed` lists the files this load unticked because their diff
-- changed; they join those marked by earlier loads of the same review.
-- Files take the PR files' shape, so every renderer works unchanged.
function M.set_local(info)
  scope = info.scope
  local_info = {
    base_label = info.base_label,
    branch = info.branch,
    root = info.root,
    arg = info.arg,
    note = info.note,
    tree = info.tree,
    commit = info.commit,
    viewed_key = info.viewed_key,
  }
  changed_files = info.files
  merge_base_oid = info.base_oid
  base_oid = info.base_oid
  -- Set both every time, so leaving a commit for another scope clears them.
  head_oid = info.head_oid or ""
  is_local_checkout = info.head_oid == nil
  checked_files = {}
  for path in pairs(info.viewed or {}) do
    checked_files[path] = true
  end

  local key = table.concat({ info.root or "", info.branch or "", info.viewed_key or info.scope }, "\0")
  local previous = changed_since_viewed_by_review[key] or {}
  changed_since_viewed = {}
  changed_since_viewed_by_review[key] = changed_since_viewed
  local in_diff = {}
  for _, f in ipairs(info.files or {}) do in_diff[f.path] = true end
  for _, list in ipairs({ vim.tbl_keys(previous), info.changed_since_viewed or {} }) do
    for _, path in ipairs(list) do
      if in_diff[path] and not checked_files[path] then changed_since_viewed[path] = true end
    end
  end
end

-- ------- PR data loading -------

function M.set_pr(data)
  local pr = data.data.repository.pullRequest
  pr_id = pr.id
  pr_number = pr.number
  pr_title = pr.title
  pr_state = pr.state
  base_ref = pr.baseRefName
  base_oid = pr.baseRefOid
  head_ref = pr.headRefName
  head_oid = pr.headRefOid
  local head_repo = get(pr, "headRepository", nil)
  if head_repo then
    head_repo_owner = head_repo.owner.login
    head_repo_name = head_repo.name
  end

  changed_files = pr.files.nodes

  changed_since_viewed = {}
  checked_files = {}
  for _, f in ipairs(changed_files) do
    if get(f, "viewerViewedState", "") == "VIEWED" then
      checked_files[f.path] = true
    end
  end

  -- Pick up an existing pending review if one exists
  local reviews = get(pr, "reviews", nil)
  if reviews then
    local nodes = get(reviews, "nodes", {})
    for _, review in ipairs(nodes) do
      if review.state == "PENDING" then
        pending_review_id = review.id
        break
      end
    end
  end
end

-- Called after every change to the threads (set_threads, set_thread), when
-- set: the comments list (comments.lua) refreshes itself from it. reset()
-- does not call it; closing the review clears the list itself.
M.on_threads_changed = nil

local function threads_changed()
  if M.on_threads_changed then M.on_threads_changed() end
end

function M.set_threads(thread_nodes)
  threads = {}
  for _, t in ipairs(thread_nodes) do
    threads[t.id] = t
  end
  threads_changed()
end

function M.get_threads() return threads end

function M.get_thread(id)
  return threads[id] or {}
end

function M.set_thread(id, data)
  threads[id] = data
  threads_changed()
end

function M.get_threads_for_file(path)
  local result = {}
  for _, t in pairs(threads) do
    if get(t, "path", "") == path then
      result[#result + 1] = t
    end
  end
  return result
end

-- ------- Repo detection -------

-- Set the repo from the clone's base remote (see remotes.pick_base()).
function M.get_repo_info()
  local base = remotes.pick_base(remotes.list())
  if not base then
    vim.notify("[gh-review] Not in a git repository or no remotes", vim.log.levels.ERROR)
    return false
  end

  local info = url.parse_remote(base.url)
  if info then
    repo_owner = info.owner
    repo_name = info.name
    repo_host = url.web_host(info)
    repo_remote = base.name
    return true
  end

  vim.notify("[gh-review] Could not parse Git remote URL: " .. base.url, vim.log.levels.ERROR)
  return false
end

function M.set_repo_info(owner, name, host, remote)
  repo_owner = owner
  repo_name = name
  repo_host = host or "github.com"
  repo_remote = remote or ""
end

-- ------- Participants -------

function M.get_participants()
  local seen = {}
  local result = {}
  for _, t in pairs(threads) do
    local comments_obj = get(t, "comments", {})
    local comments = get(comments_obj, "nodes", {})
    for _, c in ipairs(comments) do
      local author_obj = get(c, "author", {})
      local login = get(author_obj, "login", "")
      if login ~= "" and not seen[login] then
        seen[login] = true
        result[#result + 1] = login
      end
    end
  end
  table.sort(result)
  return result
end

-- ------- Reset -------

function M.reset()
  pr_id = ""
  pr_number = 0
  pr_title = ""
  pr_state = ""
  base_ref = ""
  base_oid = ""
  head_ref = ""
  head_oid = ""
  head_repo_owner = ""
  head_repo_name = ""
  merge_base_oid = ""
  repo_owner = ""
  repo_name = ""
  repo_host = ""
  repo_remote = ""
  changed_files = {}
  checked_files = {}
  -- Kept for the session: reopening the review shows them again.
  changed_since_viewed = {}
  threads = {}
  pending_review_id = ""
  files_bufnr = -1
  left_bufnr = -1
  right_bufnr = -1
  thread_bufnr = -1
  thread_winid = -1
  diff_path = ""
  is_local_checkout = false
  saved_win_opts = nil
  scope = "pr"
  local_info = {}
end

return M
