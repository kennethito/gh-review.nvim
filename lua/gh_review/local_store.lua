-- Review comments for local scopes, saved per branch under the git directory.
-- Comments on a commit (or range) are not about a branch, so they share one
-- file for the whole repository instead.
--
-- Threads keep the GitHub GraphQL shape, so signs, the thread buffer, preview,
-- and navigation render them unchanged. A comment's pullRequestReview.state is
-- "PENDING" until it has been sent to an agent, then "COMMENTED".

local local_git = require("gh_review.local_git")

local M = {}

local store_path = nil
local data = nil

local function empty()
  -- replies: draft replies to existing GitHub threads (PR drafts).
  return { version = 1, next_id = 1, threads = {}, viewed = {}, replies = {} }
end

-- Where PR drafts are kept; nil means Neovim's data directory. Tests point it
-- at a temp dir.
M.drafts_dir = nil

-- A PR's drafts live outside the repo, so they work without a checkout.
function M.path_for_pr(host, owner, name, number)
  local dir = M.drafts_dir or (vim.fn.stdpath("data") .. "/gh-review/drafts")
  return string.format("%s/%s/%s/%s/%d.json", dir, host, owner, name, number)
end

function M.path_for(root, branch)
  local dir = local_git.common_dir(root)
  if not dir then return nil end
  return string.format("%s/gh-review/%s.json", dir, (branch:gsub("[^%w%._-]", "__")))
end

-- Commit reviews: one file per repository, each thread tagged with the
-- compared pair of shas it was written on (`commit`).
function M.path_for_commits(root)
  local dir = local_git.common_dir(root)
  if not dir then return nil end
  return dir .. "/gh-review/commits/reviews.json"
end

function M.load(path)
  store_path = path
  data = empty()
  local file = io.open(path, "r")
  if file then
    local ok, decoded = pcall(vim.json.decode, file:read("*a"))
    file:close()
    if ok and type(decoded) == "table" and decoded.version == 1 then
      data = vim.tbl_extend("force", empty(), decoded)
    else
      vim.notify("[gh-review] Ignoring unreadable comment store " .. path, vim.log.levels.WARN)
    end
  end
  return data
end

-- Write to a temp file and rename it over the store, so a crash never leaves
-- half a file behind.
function M.save()
  if not store_path then return false end
  vim.fn.mkdir(vim.fs.dirname(store_path), "p")
  local tmp = store_path .. ".tmp"
  local file = io.open(tmp, "w")
  if not file then
    vim.notify("[gh-review] Could not write " .. tmp, vim.log.levels.ERROR)
    return false
  end
  file:write(vim.json.encode(data))
  file:close()
  local ok, err = os.rename(tmp, store_path)
  if not ok then
    vim.notify("[gh-review] Could not save comments: " .. tostring(err), vim.log.levels.ERROR)
  end
  return ok
end

local function next_id(prefix)
  local id = string.format("%s_%d", prefix, data.next_id)
  data.next_id = data.next_id + 1
  return id
end

local function new_comment(body)
  return {
    id = next_id("local_comment"),
    body = body,
    author = { login = "you" },
    createdAt = os.date("!%Y-%m-%dT%H:%M:%SZ"),
    pullRequestReview = { state = "PENDING" },
  }
end

local function find(id)
  for _, t in ipairs(data.threads) do
    if t.id == id then return t end
  end
  return nil
end

-- Whether a thread belongs to the review being looked at: a commit review
-- (`commit_key`, the pair of shas) sees only its own comments, any other
-- scope none of them.
local function in_review(t, commit_key)
  if commit_key then return t.commit == commit_key end
  return t.commit == nil
end

-- Threads a scope shows: right-side comments sit on working-tree lines and show
-- in every scope; left-side ones only against the base they were made on. A
-- commit review shows what was written on that commit, on either side.
function M.threads_for(left_base, commit_key)
  local result = {}
  for _, t in ipairs(data.threads) do
    if in_review(t, commit_key) and (commit_key or t.diffSide ~= "LEFT" or t.left_base == left_base) then
      result[#result + 1] = t
    end
  end
  return result
end

-- fields: path, line, startLine, diffSide, anchor (lines), anchor_total, left_base
function M.add_thread(fields, body)
  local t = vim.tbl_extend("force", fields, {
    id = next_id("local_thread"),
    isResolved = false,
    isOutdated = false,
    comments = { nodes = { new_comment(body) } },
  })
  data.threads[#data.threads + 1] = t
  M.save()
  return t
end

function M.reply(thread_id, body)
  local t = find(thread_id)
  if not t then return nil end
  t.comments.nodes[#t.comments.nodes + 1] = new_comment(body)
  M.save()
  return t
end

function M.set_resolved(thread_id, resolved)
  local t = find(thread_id)
  if not t then return nil end
  t.isResolved = resolved
  M.save()
  return t
end

-- Viewed marks, path -> the file's fingerprint when it was ticked (see
-- local_git.changed_files). Stores from before fingerprints hold `true`, which
-- reconcile_viewed upgrades.
function M.viewed(scope)
  return data.viewed[scope] or {}
end

-- `viewed`: the file's fingerprint (or true when unknown) to tick it, false or
-- nil to untick it.
function M.set_viewed(scope, path, viewed)
  data.viewed[scope] = data.viewed[scope] or {}
  data.viewed[scope][path] = viewed or nil
  M.save()
end

-- Untick every file whose diff has changed since it was ticked, the way GitHub
-- does for a PR. `fingerprints` maps each file in the diff now to its
-- fingerprint. A legacy `true` mark takes the current fingerprint. Marks on
-- files no longer in the diff are kept: if one comes back with the same diff,
-- it is still viewed. Saves once, only when something changed; returns the
-- unticked paths.
function M.reconcile_viewed(scope, fingerprints)
  local marks = data.viewed[scope]
  local changed = {}
  if not marks then return changed end
  local dirty = false
  for path, mark in pairs(marks) do
    local current = fingerprints[path]
    if current and mark ~= current then
      dirty = true
      if mark == true then
        marks[path] = current
      else
        marks[path] = nil
        changed[#changed + 1] = path
      end
    end
  end
  if dirty then M.save() end
  table.sort(changed)
  return changed
end

local function is_unsent(t)
  for _, c in ipairs(t.comments.nodes) do
    if c.pullRequestReview.state == "PENDING" then return true end
  end
  return false
end

-- Unresolved threads with a comment not yet sent to an agent (of one commit
-- review when `commit_key` is given, otherwise outside every commit review).
function M.unsent(commit_key)
  local result = {}
  for _, t in ipairs(data.threads) do
    if in_review(t, commit_key) and not t.isResolved and is_unsent(t) then
      result[#result + 1] = t
    end
  end
  return result
end

function M.mark_sent(thread_ids)
  local wanted = {}
  for _, id in ipairs(thread_ids) do wanted[id] = true end
  for _, t in ipairs(data.threads) do
    if wanted[t.id] then
      for _, c in ipairs(t.comments.nodes) do
        c.pullRequestReview.state = "COMMENTED"
      end
    end
  end
  M.save()
end

-- A draft reply to a GitHub thread. first_comment_id is what the reply
-- mutation takes as inReplyTo.
-- agent_only: a note for the agent on a GitHub thread, never published.
function M.add_reply(thread_id, first_comment_id, body, agent_only)
  local reply = new_comment(body)
  reply.thread_id = thread_id
  reply.first_comment_id = first_comment_id
  reply.agent_only = agent_only or nil
  data.replies[#data.replies + 1] = reply
  M.save()
  return reply
end

function M.replies()
  return data and data.replies or {}
end

function M.threads()
  return data and data.threads or {}
end

function M.remove_thread(id)
  for i, t in ipairs(data.threads) do
    if t.id == id then
      table.remove(data.threads, i)
      break
    end
  end
  M.save()
end

function M.remove_reply(id)
  for i, r in ipairs(data.replies) do
    if r.id == id then
      table.remove(data.replies, i)
      break
    end
  end
  M.save()
end

-- Comments written here have ids "local_comment_N"; GitHub's never match.
function M.is_local_comment(id)
  return type(id) == "string" and id:find("^local_comment_") ~= nil
end

-- Where a comment lives, by id:
--   { kind = "reply",   reply }            a draft reply to a GitHub thread
--   { kind = "thread",  thread, comment }  the first comment of a thread
--   { kind = "comment", thread, comment }  a later comment of a thread
-- Deleting a "thread" comment deletes the whole thread.
function M.locate_comment(id)
  if not data then return nil end
  for _, r in ipairs(data.replies) do
    if r.id == id then return { kind = "reply", reply = r } end
  end
  for _, t in ipairs(data.threads) do
    for i, c in ipairs(t.comments.nodes) do
      if c.id == id then
        return { kind = i == 1 and "thread" or "comment", thread = t, comment = c }
      end
    end
  end
  return nil
end

-- Delete a comment as described by locate_comment; returns its kind, or nil
-- when there is no such comment.
function M.delete_comment(id)
  local found = M.locate_comment(id)
  if not found then return nil end
  if found.kind == "reply" then
    M.remove_reply(id)
  elseif found.kind == "thread" then
    M.remove_thread(found.thread.id)
  else
    local nodes = found.thread.comments.nodes
    for i, c in ipairs(nodes) do
      if c.id == id then
        table.remove(nodes, i)
        break
      end
    end
    M.save()
  end
  return found.kind
end

-- Replace a comment's body (in a thread or a draft reply).
function M.update_comment(id, body)
  local found = M.locate_comment(id)
  if not found then return false end
  (found.reply or found.comment).body = body
  M.save()
  return true
end

-- PR drafts not yet published: unresolved draft threads and draft replies.
-- PR drafts waiting to be published: agent notes never are.
function M.draft_count()
  if not data then return 0 end
  local n = 0
  for _, r in ipairs(data.replies) do
    if not r.agent_only then n = n + 1 end
  end
  for _, t in ipairs(data.threads) do
    if not t.isResolved and not t.agent_only then n = n + 1 end
  end
  return n
end

-- Notes kept for the agent only (threads and replies).
function M.agent_note_count()
  if not data then return 0 end
  local n = 0
  for _, r in ipairs(data.replies) do
    if r.agent_only then n = n + 1 end
  end
  for _, t in ipairs(data.threads) do
    if not t.isResolved and t.agent_only then n = n + 1 end
  end
  return n
end

-- Delete PR drafts (what: "drafts"), agent notes ("notes"), or both ("all").
function M.clear_drafts(what)
  what = what or "all"
  local function keep(item)
    if what == "all" then return false end
    return (item.agent_only and true or false) == (what == "drafts")
  end
  data.threads = vim.tbl_filter(keep, data.threads)
  data.replies = vim.tbl_filter(keep, data.replies)
  M.save()
end

function M.is_loaded()
  return data ~= nil
end

-- Drop every unsent comment, and threads left with none. Like unsent(), this
-- touches one commit review, or everything outside them.
function M.discard_unsent(commit_key)
  local kept = {}
  for _, t in ipairs(data.threads) do
    if not in_review(t, commit_key) then
      kept[#kept + 1] = t
      goto continue
    end
    local comments = {}
    for _, c in ipairs(t.comments.nodes) do
      if c.pullRequestReview.state ~= "PENDING" then
        comments[#comments + 1] = c
      end
    end
    if #comments > 0 then
      t.comments.nodes = comments
      kept[#kept + 1] = t
    end
    ::continue::
  end
  data.threads = kept
  M.save()
end

function M.reset()
  store_path = nil
  data = nil
end

return M
