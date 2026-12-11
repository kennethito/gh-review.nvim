-- gh-review.nvim -- GitHub PR code review plugin for Neovim 0.10+

if vim.g.loaded_gh_review then
  return
end
vim.g.loaded_gh_review = true

if vim.fn.has("nvim-0.10") ~= 1 then
  vim.notify("gh-review.nvim requires Neovim 0.10+", vim.log.levels.ERROR)
  return
end

-- Commands
local SCOPES = { "pr", "branch", "uncommitted", "turn", "commit" }

local function starts_with(lead)
  return function(s) return s:find(lead, 1, true) == 1 end
end

local function complete_scope(arg_lead, cmd_line)
  -- The first argument is a scope; after "commit" comes a ref, offered as
  -- recent short shas. Any other scope's argument (a base, a PR) is free text.
  local words = vim.split(vim.trim(cmd_line), "%s+")
  -- How many words (the command included) are complete before the one being typed.
  local done = #words - (cmd_line:find("%s$") and 0 or 1)
  if done == 1 then
    return vim.tbl_filter(starts_with(arg_lead), SCOPES)
  end
  if done == 2 and words[2] == "commit" then
    return vim.tbl_filter(starts_with(arg_lead), require("gh_review.commits").recent_shas(30))
  end
  return {}
end

vim.api.nvim_create_user_command("GHReview", function(opts)
  require("gh_review").open(opts.args)
end, { nargs = "*", complete = complete_scope, desc = "Open a review: [PR number|url] or branch [base] | uncommitted | turn | commit [ref]" })

vim.api.nvim_create_user_command("GHReviewScope", function(opts)
  require("gh_review").set_scope(opts.fargs[1], opts.fargs[2])
end, { nargs = "+", complete = complete_scope, desc = "Switch scope: pr | branch [base] | uncommitted | turn | commit [ref]" })

vim.api.nvim_create_user_command("GHReviewSend", function()
  require("gh_review").send()
end, { nargs = 0, desc = "Send comments to a running coding agent" })

vim.api.nvim_create_user_command("GHReviewCopy", function()
  require("gh_review").copy()
end, { nargs = 0, desc = "Copy the comments :GHReviewSend would send" })

vim.api.nvim_create_user_command("GHReviewTurn", function()
  require("gh_review").mark_turn()
end, { nargs = 0, desc = "Mark the last-turn baseline now" })

vim.api.nvim_create_user_command("GHReviewToggle", function(opts)
  require("gh_review").toggle(opts.args)
end, { nargs = 1, desc = "Switch the open review's view | files | stack | tree | position",
  complete = function() return require("gh_review").TOGGLE_NAMES end })

vim.api.nvim_create_user_command("GHReviewFiles", function()
  require("gh_review").toggle_files()
end, { nargs = 0, desc = "Toggle the files list" })

vim.api.nvim_create_user_command("GHReviewStart", function()
  require("gh_review").start_review()
end, { nargs = 0, desc = "Start a pending review (PR)" })

vim.api.nvim_create_user_command("GHReviewSubmit", function()
  require("gh_review").submit_review()
end, { nargs = 0, desc = "Submit the review (PR) or send to the agent (local scopes)" })

vim.api.nvim_create_user_command("GHReviewDiscard", function()
  require("gh_review").discard_review()
end, { nargs = 0, desc = "Discard the pending review, or unsent local comments" })

vim.api.nvim_create_user_command("GHReviewComments", function()
  require("gh_review").comments()
end, { nargs = 0, desc = "List every comment thread in the quickfix list" })

vim.api.nvim_create_user_command("GHReviewHelp", function()
  require("gh_review.help").open()
end, { nargs = 0, desc = "Show every key and command" })

vim.api.nvim_create_user_command("GHReviewClose", function()
  require("gh_review").close()
end, { nargs = 0, desc = "Close the review" })

-- Highlight groups
vim.api.nvim_set_hl(0, "GHReviewThread", { default = true, ctermfg = "Blue", fg = "#58a6ff" })
vim.api.nvim_set_hl(0, "GHReviewThreadResolved", { default = true, ctermfg = "Green", fg = "#3fb950" })
vim.api.nvim_set_hl(0, "GHReviewThreadPending", { default = true, ctermfg = "Yellow", fg = "#d29922" })
vim.api.nvim_set_hl(0, "GHReviewThreadAgent", { default = true, ctermfg = "Magenta", fg = "#bc8cff" })
vim.api.nvim_set_hl(0, "GHReviewVirtText", { default = true, ctermfg = "Gray", fg = "#8b949e", italic = true })
-- The comment buffer's banner and the panels' first line: where the text goes,
-- in the colour of its sign, shown reversed so it reads as a bar.
vim.api.nvim_set_hl(0, "GHReviewBannerAgent", { default = true, ctermfg = "Magenta", fg = "#bc8cff", bold = true, reverse = true })
vim.api.nvim_set_hl(0, "GHReviewBannerDraft", { default = true, ctermfg = "Yellow", fg = "#d29922", bold = true, reverse = true })
vim.api.nvim_set_hl(0, "GHReviewBannerPost", { default = true, ctermfg = "Red", fg = "#f85149", bold = true, reverse = true })
vim.api.nvim_set_hl(0, "GHReviewBannerLocal", { default = true, link = "GHReviewBannerAgent" })
-- Files list: folder rows in the tree layout
vim.api.nvim_set_hl(0, "GHReviewFilesDir", { default = true, link = "Directory" })
-- The commit list's lines that the open commit review covers.
vim.api.nvim_set_hl(0, "GHReviewCommitsCurrent", { default = true, link = "DiffChange" })
-- A removed line's base line number in the unified view.
vim.api.nvim_set_hl(0, "GHReviewUnifiedLineNr", { default = true, link = "LineNr" })
-- Stack view
vim.api.nvim_set_hl(0, "GHReviewStackNew", { default = true, ctermfg = "Green", fg = "#3fb950" })
vim.api.nvim_set_hl(0, "GHReviewStackChanged", { default = true, ctermfg = "Yellow", fg = "#d29922" })
vim.api.nvim_set_hl(0, "GHReviewStackDeleted", { default = true, ctermfg = "Red", fg = "#f85149" })
vim.api.nvim_set_hl(0, "GHReviewStackContext", { default = true, link = "Comment" })
vim.api.nvim_set_hl(0, "GHReviewStackEntry", { default = true, bold = true })
vim.api.nvim_set_hl(0, "GHReviewStackSection", { default = true, link = "Title" })
vim.api.nvim_set_hl(0, "GHReviewStackDynamic", { default = true, ctermfg = "Cyan", fg = "#39c5cf" })
vim.api.nvim_set_hl(0, "GHReviewStackData", { default = true, ctermfg = "Magenta", fg = "#bc8cff" })
vim.api.nvim_set_hl(0, "GHReviewStackGuide", { default = true, link = "NonText" })
vim.api.nvim_set_hl(0, "GHReviewStackShared", { default = true, ctermfg = "Red", fg = "#ff7b72", bold = true })
-- The check after a stack row whose file is marked reviewed.
vim.api.nvim_set_hl(0, "GHReviewStackReviewed", { default = true, link = "DiagnosticOk" })

-- Colours derived from the colour scheme, recomputed when it changes.

-- `a` moved towards `b` by `t` per RGB channel (t > 1 goes past `b`, t < 0
-- away from it), each channel clamped to 0-255.
local function mix(a, b, t)
  local out = 0
  for shift = 16, 0, -8 do
    local x, y = bit.band(bit.rshift(a, shift), 0xff), bit.band(bit.rshift(b, shift), 0xff)
    local v = math.max(0, math.min(255, math.floor(x + (y - x) * t + 0.5)))
    out = out + bit.lshift(v, shift)
  end
  return out
end

local function get_hl(name)
  return vim.api.nvim_get_hl(0, { name = name, link = false })
end

-- What derive last set each group to.
local derived = {}

-- Define one of our groups as a default, replacing what it set for the previous
-- colour scheme, unless the user defined the group themselves, which always
-- wins. Ours is told apart by its value: Neovim drops the `default` flag from
-- every group whenever Normal is set, so the flag can't say.
local function derive(name, spec)
  local existing = vim.api.nvim_get_hl(0, { name = name, create = false })
  local last = derived[name]
  local ours = not next(existing) or existing.default
    or (last and existing.link == last.link and existing.bg == last.bg)
  if not ours then return end
  derived[name] = spec
  vim.api.nvim_set_hl(0, name, vim.tbl_extend("force", spec, { default = true, force = true }))
end

local function derived_highlights()
  local normal, add, delete = get_hl("Normal"), get_hl("DiffAdd"), get_hl("DiffDelete")

  -- The cursor line on an added line in the unified view: the colour scheme's
  -- DiffAdd background pushed 15% away from the text colour (linear
  -- extrapolation), so it stays distinct from the added lines around it,
  -- darkens in dark schemes and lightens in light ones, and dim text (comments,
  -- doc strings) gets more contrast on the cursor line, not less.
  if add.bg and normal.fg then
    derive("GHReviewUnifiedCursorLine", { bg = mix(add.bg, normal.fg, -0.15) })
  else
    derive("GHReviewUnifiedCursorLine", { link = "Visual" })
  end

  -- The changed words of a changed line, GitHub style: the line's own colour
  -- made 2.2 times as strong (its distance from the Normal background), so
  -- words stand out on added and removed lines alike and keep their side's
  -- hue. DiffText, which most schemes make one blue for both sides, is the
  -- fallback when the scheme leaves the colours out.
  local function word(line_bg)
    if normal.bg and line_bg then return { bg = mix(normal.bg, line_bg, 2.2) } end
    return { link = "DiffText" }
  end
  derive("GHReviewWordAdd", word(add.bg))
  derive("GHReviewWordDelete", word(delete.bg))

  -- Whole changed lines in the side-by-side view: new in the head pane, old
  -- in the base pane, where Vim would give both sides DiffChange.
  derive("GHReviewLineAdd", { link = "DiffAdd" })
  derive("GHReviewLineDelete", { link = "DiffDelete" })
end
derived_highlights()
vim.api.nvim_create_autocmd("ColorScheme", {
  group = vim.api.nvim_create_augroup("gh_review_highlights", { clear = true }),
  callback = derived_highlights,
})

-- Fold guard for diff buffers. Other plugins (LSP, linters) asynchronously
-- override foldmethod on diff buffers; this puts it back. It stands down
-- entirely when the user has turned fold management off, because fighting for
-- an option they asked us to leave alone is the bug, not the feature.
local fold_guard = vim.api.nvim_create_augroup("gh_review_fold_guard", { clear = true })
vim.api.nvim_create_autocmd("OptionSet", {
  group = fold_guard,
  pattern = "foldmethod",
  callback = function()
    local fold = require("gh_review.config").options.fold
    if not fold.enabled then return end
    local bufnr = vim.api.nvim_get_current_buf()
    -- Only a window in diff mode: the unified view folds the head file
    -- manually, and forcing diff folding there folds the whole file away.
    if vim.b[bufnr].gh_review_diff and vim.wo.diff and vim.wo.foldmethod ~= "diff" then
      vim.cmd(string.format("noautocmd setlocal foldmethod=diff foldlevel=%d", fold.level))
    end
  end,
})
vim.api.nvim_create_autocmd("OptionSet", {
  group = fold_guard,
  pattern = "foldenable",
  callback = function()
    if not require("gh_review.config").options.fold.enabled then return end
    local bufnr = vim.api.nvim_get_current_buf()
    if vim.b[bufnr].gh_review_diff and vim.wo.diff and not vim.wo.foldenable then
      vim.cmd("noautocmd setlocal foldenable")
    end
  end,
})
