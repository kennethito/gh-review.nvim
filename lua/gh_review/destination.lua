-- Where a comment goes: to the coding agent or to GitHub, and whether it is
-- there yet. One place decides it for the comment buffer's banner, the tags on
-- each comment, the diff's end-of-line labels and the panels, so they agree.
--
-- PENDING on a comment's pullRequestReview means three things: an unsent local
-- comment, a PR draft or agent note kept on this machine, and a comment in a
-- pending review on GitHub. The checks below go in an order that tells them
-- apart: agent note, local scope, draft, GitHub pending, published.

local state = require("gh_review.state")

local M = {}

local function drafts()
  return require("gh_review.pr_drafts")
end

local function review_state(c)
  local review = state.get(c, "pullRequestReview", {})
  if type(review) ~= "table" then return "" end
  return state.get(review, "state", "")
end

-- The tag on a comment's author line in the thread view: text and highlight.
function M.comment_tag(t, c)
  if state.is_local_mode() then
    if review_state(c) == "PENDING" then return "[not sent]", "GHReviewThreadPending" end
    return "[sent to agent]", "GHReviewThreadAgent"
  end
  local draft_thread = drafts().is_draft_thread(state.get(t, "id", ""))
  if c.agent_only or (draft_thread and t.agent_only) then return "[agent note]", "GHReviewThreadAgent" end
  if draft_thread and t.isResolved then return "[resolved draft]", "GHReviewThreadResolved" end
  if c.draft or draft_thread then return "[GitHub draft]", "GHReviewThreadPending" end
  if review_state(c) == "PENDING" then return "[pending review]", "GHReviewThreadPending" end
  return "[on GitHub]", "GHReviewThread"
end

-- "alice (2025-01-15): [on GitHub]", and where the tag starts (byte offset)
-- and its highlight, for an extmark.
function M.author_line(t, c)
  local author = state.get(state.get(c, "author", {}), "login", "unknown")
  local created = (state.get(c, "createdAt", "")):gsub("T.*", "")
  local head = string.format("%s (%s):", author, created)
  local tag, hl = M.comment_tag(t, c)
  return head .. " " .. tag, #head + 1, hl
end

-- The label before a thread's end-of-line text in the diff, or nil for a
-- thread that is plainly on GitHub. The text shown is the first comment's, so
-- a note or draft added as a reply to someone's GitHub thread says so ("+ ..."),
-- rather than making their comment look like it goes anywhere.
function M.thread_label(t)
  if state.is_local_mode() then return "→ agent", "GHReviewThreadAgent" end
  local nodes = state.get(state.get(t, "comments", {}), "nodes", {})
  local last = nodes[#nodes]
  if drafts().is_draft_thread(state.get(t, "id", "")) then
    if t.agent_only then return "→ agent", "GHReviewThreadAgent" end
    -- :GHReviewSubmit leaves resolved drafts out.
    if t.isResolved then return "→ resolved draft", "GHReviewThreadResolved" end
    return "→ GitHub draft", "GHReviewThreadPending"
  end
  if t.agent_only then return "→ agent", "GHReviewThreadAgent" end
  if not last then return nil end
  if last.agent_only then return "+ note for agent", "GHReviewThreadAgent" end
  if last.draft then return "+ draft reply", "GHReviewThreadPending" end
  if review_state(last) == "PENDING" then
    return #nodes == 1 and "→ pending review" or "+ pending reply", "GHReviewThreadPending"
  end
  return nil
end

-- What the comment buffer's banner says about where a new comment or reply
-- goes. agent_only and locked are the buffer's switch state (PR drafts only);
-- resolved_draft: the buffer is a resolved draft thread, which is not published.
-- Returns text, highlight group, and whether `ga` can switch it.
function M.banner(agent_only, locked, resolved_draft)
  if state.is_local_mode() then
    return "FOR THE AGENT · sent with :GHReviewSend", "GHReviewBannerLocal", false
  end
  if drafts().enabled() then
    if agent_only then
      return "AGENT NOTE · goes to the agent, never published", "GHReviewBannerAgent", not locked
    end
    if resolved_draft then
      return "RESOLVED GITHUB DRAFT · not published while resolved", "GHReviewBannerDraft", false
    end
    return "GITHUB DRAFT · published with :GHReviewSubmit", "GHReviewBannerDraft", not locked
  end
  -- Drafts off: a comment goes to GitHub now, into the pending review when
  -- one is open (only you see it until :GHReviewSubmit).
  if state.is_review_active() then
    return "PENDING REVIEW ON GITHUB · published with :GHReviewSubmit", "GHReviewBannerDraft", false
  end
  return "POSTS TO GITHUB ON SAVE", "GHReviewBannerPost", false
end

return M
