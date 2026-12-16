# gh-review.nvim

A Neovim 0.10+ plugin for reviewing GitHub pull requests entirely within Neovim.

Side-by-side diffs, review threads, code suggestions, and review submission — all driven by the `gh` CLI.

Also available for Vim 9.0+: [gh-review.vim](https://github.com/gh-tui-tools/gh-review.vim).

## Goal

This plugin — which is designed for the use case where you’ve already identified a specific PR or PR branch you’re ready to review — has just one single goal:

✅ provide the simplest means possible for performing a GitHub PR review within Neovim

Anything beyond that is a non-goal — for example:

❌ GitHub Issues, Notifications, Discussions, or Actions/Workflows\
❌ Managing labels, assignees, or requested reviewers\
❌ Browsing or searching lists of PRs\
❌ Merging or closing PRs

You are expected to perform those tasks using other tooling (for example, [gh-dash](https://github.com/dlvhdr/gh-dash)).

## Requirements

- Neovim 0.10 or later
- [`gh` CLI](https://cli.github.com), authenticated

## Installation

With [lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{ "gh-tui-tools/gh-review.nvim" }
```

With Neovim’s built-in package manager:

```sh
mkdir -p ~/.local/share/nvim/site/pack/plugins/start
cd ~/.local/share/nvim/site/pack/plugins/start
git clone https://github.com/gh-tui-tools/gh-review.nvim.git
```

No `setup()` call is required — commands register automatically. Call `setup()`
only if you want to customize keymaps or folding.

## Configuration

`setup()` is optional. These are the defaults:

```lua
require("gh_review").setup({
  fold = { enabled = true, level = 0 },
  -- Last-turn baseline: watch herdr agents; refresh an open turn review when a turn ends
  turn = { watch = true, refresh_on_end = true },
  -- Re-read an open local review on focus or window entry, and when a repo file is saved
  auto_refresh = { focus = true, save = true },
  commits = { limit = 100 }, -- how many recent commits the commit list shows
  stack = {
    notes = true,            -- stack marks as virtual text in the diff
    data_edges = true,       -- ◆ keys passed between changed functions
    tests = false,           -- walk callers in test files too
    max_depth = 12,
    max_frames = 400,
    max_context_hops = 3,    -- unchanged functions climbed above changed code
    compact = true,          -- short module names, the file only when it changes (C)
    params = false,          -- the arity, Quota.credits/1; true shows parameter names (a)
  },
  pr_drafts = true,          -- keep PR comments local until :GHReviewSubmit
  diff_view = "unified",     -- or "split" (side by side)
  diff_inline = "word",      -- mark changed words in a line: "word", "char", or "off"
  diff_follow = true,        -- a jump (gd, gF, :e) to another changed file opens it as a diff
  line_numbers = "relative", -- diff windows: "relative" (cursor line absolute, the rest relative), "absolute", or false
  reload_guard = true,       -- ask before :w undoes changes reloaded from disk (see "Staying current")
  files_position = "auto",   -- "left" when the editor is at least files_auto_width columns wide as a review opens, else "bottom"; or "left" / "bottom"
  files_auto_width = 160,
  files_view = "tree",       -- changed files grouped in folders you can fold; or "flat"
  files_size = { bottom = 12, left = 50 },
  keymaps = {
    diff = {
      thread_open  = "gt",
      comment      = "gc",
      suggestion   = "gs",
      next_thread  = "]t",
      prev_thread  = "[t",
      preview      = "K",
      toggle_files = "gf",
      goto_file    = "gF",
      to_stack     = "gS",   -- show the function under the cursor in the stack view
      close        = "q",
      -- off by default: the head pane is your real file
      send              = false,
      scope_pr          = false,
      scope_branch      = false,
      scope_uncommitted = false,
      scope_turn        = false,
      scope_commit      = false,
      next_frame        = "]s",
      prev_frame        = "[s",
      help              = "g?",   -- the head pane is your file: ? stays search
      toggle_view       = "gu",
      next_hunk         = "]c",
      prev_hunk         = "[c",
      refresh           = "gR",   -- plain R is Replace mode in the head pane
    },
    files = {
      open          = "<CR>",
      open_mouse    = "<2-LeftMouse>",
      toggle_viewed = "v",
      refresh       = "R",
      toggle_files  = "gf",
      close         = "q",
      send              = "S",
      scope_pr          = "p",
      scope_branch      = "b",
      scope_uncommitted = "u",
      scope_turn        = "t",
      scope_commit      = "c",
      toggle_stack      = "s",
      toggle_fold       = "<Tab>",
      toggle_params     = "a",
      toggle_compact    = "C",
      toggle_position   = "P",
      toggle_tree       = "T",
      help              = "?",
      toggle_view       = "gu",
    },
    thread = {
      submit       = "<C-s>",
      resolve      = "<C-r>",
      close        = "q",
      close_insert = "<C-q>",
      toggle_agent = "ga",
    },
    commits = {                   -- the commit list (c, :GHReview commit)
      open  = "<CR>",             -- one commit; in visual mode, the selected range
      close = "q",
      help  = "?",
    },
  },
})
```

Write only the keys you want to change:

```lua
require("gh_review").setup({
  keymaps = {
    diff  = { preview = false },      -- keep K for LSP hover
    files = { toggle_viewed = "<Space>" },  -- if <Space> is not your leader
  },
  fold = { level = 99 },              -- diff folds, but open on arrival
})
```

Any action takes a string, a list of strings (every key is mapped, e.g. `to_stack = { "gS", "<leader>rvs" }` in `diff`), or `false`. The help lists all of an action's keys; a winbar or hint with room for one shows the first.

Keys may use `<leader>` and `<localleader>` (e.g. `comment = "<leader>rc"`). The help, the winbars and the hints show them as the key you press: `<Space>rc` when `mapleader` is a space, `\rc` when it is unset.

### Keymaps

A mapping is either a string, which remaps it, or `false`, which drops it.
Omitted keys keep their defaults. An unrecognized surface, action, or value
type is reported through `vim.notify` and the whole `setup()` call is ignored,
so a typo fails loudly rather than half-applying.

The reply hint in the thread buffer names whichever keys you configured, and
omits any action you disabled.

### Folding

| Value | Effect |
|-------|--------|
| `fold = { enabled = true, level = 0 }` | Default. Diff folding, everything closed. |
| `fold = { enabled = true, level = 99 }` | Diff folding, everything open on arrival. |
| `fold = false` | No fold management at all. |

`fold = false` is shorthand for `fold = { enabled = false }`.

Neovim’s `:diffthis` sets `foldmethod=diff` by itself, so disabling folding
means the plugin actively sets `nofoldenable` once. After that it leaves
folding alone entirely — including declining to restore `foldmethod` if
another plugin changes it, which it does do in the other two modes.

## Workflows

The plugin has two main workflows: A “checkout” workflow, and a “no-checkout” workflow.

### Checkout workflow

Typically used by a project maintainer reviewing a contributor’s PR. The branch is checked out locally so the reviewer can make edits, commit fixes, and push directly.

```vim
:GHReview 123          " PR number (checks out the branch)
:GHReview              " auto-detect from current branch
```

- The right/head diff buffer is editable — `:w` writes to the working tree.
- External file changes are detected and the plugin prompts to reload.
- `git push` pushes changes back to the PR branch (works for fork PRs too).

### No-checkout workflow

Typically used by a non-maintainer reviewer who only needs to read the diff and leave comments.

```vim
:GHReview https://github.com/owner/repo/pull/123
:GHReview https://git.example.com/owner/repo/pull/123   " GitHub Enterprise host
```

When the URL refers to a different repo than the current working directory, no checkout is attempted. The right/head diff buffer is read-only, but comments, suggestions, and review submission all work normally.

GitHub Enterprise hosts work in both workflows: The plugin sends its API requests to the host in the PR URL — or, for a PR number or the current branch, to the host of the clone’s base repo.

A PR number refers to a PR in the clone’s base repo — the same repo `gh pr list` and `gh pr view` use. That’s the remote that `gh repo set-default` chose, if any; otherwise `upstream`, `github`, or `origin`, in that order. So in a clone of a fork, PR numbers refer to the parent repo’s PRs.

### Drafts: nothing reaches GitHub until you publish

On a PR, writing a comment or reply (`:w` or `<C-s>` in the comment buffer) saves it as a **draft on this machine**, under Neovim's data directory (`stdpath("data")/gh-review/drafts/`). Drafts show as pending (`CP`), survive restarts, and work with or without a checkout. Nothing is sent to GitHub, and nobody is notified.

`:GHReviewSubmit` first shows every draft it will publish, then publishes them as one review: `c` Comment, `a` Approve, or `r` Request changes, with an optional summary. It can instead upload them to a pending review on GitHub without publishing (visible only to you, like GitHub's "Start a review"). If publishing stops part way, the drafts not yet on GitHub stay drafts and `:GHReviewSubmit` retries. `:GHReviewDiscard` asks what to delete: drafts, agent notes, or both; resolving a draft thread keeps it out of publishing.

In that panel the cursor line belongs to one comment (a title line to its first comment). `dd` deletes it after a Yes/No: the first comment of a draft thread deletes the whole thread, a later one only that comment, a draft reply just the reply. `e` edits it in a small float (`:w` saves, `q` cancels). The list and counts update as you go, and the panel closes once no drafts are left.

**Agent notes.** `ga` in the comment buffer switches a new comment or reply between a GitHub draft and an **agent note**: a note for your coding agent that is never published (the window's banner says which; see [Where a comment goes](#where-a-comment-goes)). Notes show as `CA` with a "→ agent" label, are left out of `:GHReviewSubmit`, and go to the agent with `:GHReviewSend`. Replies on your own draft or note thread follow the thread, so the switch is locked there.

Set `pr_drafts = false` to post each comment when you write it, as upstream gh-review does.

### Local scopes (no PR)

Review your own working tree, or an agent's changes, the same way: no PR and no `gh` needed.

```vim
:GHReview branch [base]   " the branch against its merge base with base (default: origin's default branch)
:GHReview uncommitted     " the working tree against HEAD
:GHReview turn            " what changed since a coding agent last started working
:GHReview commit [ref]    " one commit, or a range; with no ref, pick one from a list (see below)
:GHReviewScope {pr|branch|uncommitted|turn|commit} [arg]   " switch the open review
```

- In `branch`, `uncommitted` and `turn` the head pane is always the real file in the working tree, so LSP works there. Untracked files are included. (`commit` reads the head from git instead: see below.)
- Comments are saved per branch in `.git/gh-review/<branch>.json` (inside the git directory, never the working tree). They show as pending (`CP`) until sent, and follow their lines when the file changes (marked outdated when the lines are gone). Comments on a commit are kept apart, see below.
- Viewed marks (`v`) are kept per scope and remember the diff they were made on. As on a GitHub PR, a file whose diff changes after you tick it (an agent edits it, or the base moves) is unticked on the next refresh and shows `[~]` until you tick it again; a change to another file leaves it ticked. A file changed and then changed back stays unticked. A commit's diff never changes, so its marks stay.
- `:GHReviewSend` (or `S` in the files list, or `:GHReviewSubmit`) pastes the unsent comments into a running coding agent, unsubmitted, so you can add to it before pressing Enter. It tries, in order:
  1. **herdr**: an agent in the same herdr workspace (one in this repo first; you pick if there are several). An agent waiting at a permission prompt is skipped, since the prompt would swallow the paste.
  2. **[reviewr.nvim](https://github.com/paul-enz/reviewr.nvim)**, if installed: agents in Neovim terminals, tmux, Rex, or WezTerm.
  3. The clipboard.
- `:GHReviewSend` first opens a panel with the exact text it will send; `<CR>` sends it, `y` copies it, `q` cancels. In PR scope the panel has a checkbox per kind of comment, each with its count: unresolved GitHub threads (the whole conversation), your drafts, and agent notes. `<Space>` (or `1`–`3`) ticks one, and the text updates as you do. A draft reply or note on a GitHub thread brings that thread with it, so the agent sees what it answers. Sending leaves GitHub as it is. `:GHReviewCopy` opens the same panel to copy instead.
  The cursor line in the panel belongs to one comment (a title or quote line to its item's first comment): `dd` deletes it after a Yes/No (a draft, an agent note or a local comment; the first comment of such a thread takes the whole thread with it, a later one goes alone, and GitHub's own comments are left alone), `e` edits it in a small float (`:w` saves, `q` cancels), and `-` leaves that whole numbered item out of this send only, GitHub threads included. Skipped items leave the text and are listed under it, where `-` brings one back; nothing is deleted, and the text sent is always the text shown.

**Last turn.** Inside herdr, gh-review watches the agents in the worktree while Neovim runs and snapshots the worktree when they start working (`refs/worktree/gh-review/turn-base`); when the turn ends, an open turn review refreshes. An agent counts when its cwd is in the worktree, or when its herdr pane id is listed in `GH_REVIEW_TURN_PANES` (comma-separated, read from Neovim's environment), for an agent that works from another directory but edits this repository. Otherwise it uses the newest baseline left by [herdr-reviewr](https://github.com/persiyanov/herdr-reviewr) or reviewr.nvim, or one you mark yourself with `:GHReviewTurn` before prompting.

**Staying current.** An open local review (uncommitted, branch or last turn) re-reads git and comments by itself when Neovim regains focus, when you move into the review from a window outside it (for terminals that do not report focus), and when you save a file in the repository (`:w` in the head pane counts). Events within half a second share one reload; nothing is redrawn when the working tree has not changed; and a reload that comes due while you are in insert mode or the command line waits until you leave it. Switch either trigger off with `auto_refresh = { focus = false }` or `{ save = false }`. A PR review refreshes only with `R` or `gR`, since that asks GitHub, and a commit review only with those too, since a commit does not change.

**Undo past an agent's edits.** Neovim keeps each reload of a changed file as an undo step, so undoing far enough in the head pane brings back the text from before the agent's edits, and `:w` would then overwrite them without Vim's usual "changed since reading" warning. For files the review has shown, a write whose undo state has gone back past the latest reload from disk asks first (`foo.ex: this write undoes changes reloaded from disk at 1:59 PM. Write anyway?`); Cancel leaves the file alone. Undo and redo within your own edits after the reload never asks. The guard stays on the buffer after the review closes; `reload_guard = false` turns it off.

### Reviewing a commit

Review one commit, or a range of them, however far back: no PR, no checkout, and the working tree is not involved.

```vim
:GHReview commit              " pick a commit, or a range, from the recent commits of this branch
:GHReview commit abc1234      " a sha (short or full), tag, branch, or HEAD~2
:GHReview commit main..HEAD   " a range: HEAD compared with main itself, like `git diff main HEAD`
:GHReview commit main...HEAD  " HEAD compared with its merge base with main, like a PR
```

- `c` in the files list (and `:GHReview commit` with no ref, with or without a review open) opens the commit list in a split at the bottom: `abc1234  Subject  · Author, 3 days ago`, newest first, the commits under review marked. `<CR>` reviews the commit under the cursor. Select several lines (`V` or `v`) and press `<CR>` to review them as one range, from the oldest selected commit through the newest, both included: the oldest one's parent (the empty tree for a root commit) against the newest, the same review, with the same comments, as typing `:GHReview commit <parent>..<newest>`. One selected line is the single commit. `q` closes the list and changes nothing; `?` shows the keys. `commits = { limit = 100 }` sets how many it lists, and `keymaps.commits` its keys. A range picked from the list stays on those commits when `R` re-reads it.
- A single commit is compared with its first parent (a root commit with the empty tree, a merge commit with its first parent, so it shows what the merge brought in). A range `A..B` compares B with A itself; `A...B` with the merge base of A and B. A missing side means `HEAD`. Refs are resolved to full shas when the review opens.
- The head pane is the file as that commit has it, read from git into a read-only scratch buffer, in both the side-by-side and the unified view. Keys that need the working tree do not apply: `gF` and the stack view say so, there is no LSP in the scratch buffer, and `:w` has nothing to write.
- Comments belong to the commit, not to your files: they keep the lines of the commit and never move or go outdated when the working tree changes. They are saved once per repository in `.git/gh-review/commits/reviews.json` and show only on that commit (or range). Sent or copied to an agent, each says where it came from: `In commit abc1234 (Fix the thing), path:line`, or for a range `In commits abc1234..def5678 (lines as of def5678), path:line`.
- Reviewed marks are kept per commit.
- Nothing refreshes by itself, since a commit does not change. `R` (or `gR`) re-resolves the ref, so `HEAD~1` follows new commits.

### Unified view

`gu` (in the diff or the files list) switches between unified and side-by-side, keeping the file and line. Unified is the default; `diff_view = "split"` makes side by side the default.

The unified view is one window on the head file itself, so LSP, go-to-definition, and editing work as usual. Added and changed lines are highlighted (the changed characters too), removed lines are drawn above where they were (they are not part of the file; with `line_numbers = "absolute"` they show their base line number in the number column, in `GHReviewUnifiedLineNr`, linked to `LineNr`; with `"relative"` that column stays blank, since a base line number among distances from the cursor would read as one), and unchanged stretches fold with three lines of context. `]c` / `[c` jump between changes. On added lines the cursor line uses `GHReviewUnifiedCursorLine` (by default your colour scheme's `DiffAdd` lifted towards the text colour), since the added-line background would otherwise hide it. `gc` on a line with removed lines above it asks whether to comment on that line or on the removed lines (the base side); base-side comments show on the head line their code maps to, marked `(base)`.

Inside a changed line, the changed **words** are marked in both views (`diff_inline = "word"`; `"char"` marks characters, `"off"` neither). Side by side this is Neovim's `diffopt` `inline:word` (Neovim 0.12+), set while a review diff is open and restored when it closes.

Changed words are coloured GitHub style: `GHReviewWordAdd` on new lines and `GHReviewWordDelete` on old ones, by default your colour scheme's `DiffAdd` / `DiffDelete` at a stronger shade (2.2 times as far from the `Normal` background), recomputed when the colour scheme changes. Side by side, Vim would colour a changed line `DiffChange` and its words `DiffText` in both panes, so neither reads as old or new; while a review diff is open each pane's `winhighlight` maps them to `GHReviewLineDelete` / `GHReviewWordDelete` in the base pane and `GHReviewLineAdd` / `GHReviewWordAdd` in the head pane (the line groups link to `DiffDelete` and `DiffAdd`). The mapping is window-local, keeps the window's own `winhighlight` entries, and comes off when the diff closes or switches to unified. Define any of these groups yourself to override them.

### Stack view

Press `s` in the files list to see the change as call stacks instead of files: one stack per entry point (a cron worker, a GenServer callback, a controller), from the entry down to the changed functions, with the unchanged functions on the way shown dimmed. It is built from the diff and the code itself, in the background.

```
▾   Chronos.Minute.Worker.CBB.handle_info/2  (+4 more entries)  worker_cbb.ex:44
  ~ └─ Data.Action.GameStatus.Runner.run/1  runner.ex:20
  ⇢    ├─ Data.Action.GameStatus.Runner.process_game/1  runner.ex:40
  +    │  └─ Data.Action.GameStatus.Runner.notification_score/1  runner.ex:65
       └─ Data.Action.GameStatus.Runner.finish/1  runner.ex:90
```

- Each row's mark is in the first column; the dimmed guides (`│`, `├─`, `└─`, highlight `GHReviewStackGuide`) lead from a row up to its caller, so a function's column depends only on its depth (`finish` above is called by `run`, not by `process_game`).

- Functions show with their parameter names, `Runner.process_game(game)`: a binding like `%Game{} = game` reads as `game`, defaults stay visible (`opts \\ []`), and a pure pattern (`{:tick, _}`) shows only when no clause names that position.
- Rows are compact by default: each module shows as the shortest dotted suffix no other module on screen shares (`Quota.charge`, `Assistant.Thread.load` beside `Schema.Thread.changeset`), and a frame in the same file as the frame above shows only its line (`:95`). The winbar shows the full name and path of the row under the cursor. `C` switches compact rows, `a` parameters against the arity (`Quota.charge/2`), for the session; `stack.compact` and `stack.params` set where they start.
- `+` new, `~` changed, `-` removed; `⇢` a call made asynchronously (`:timer.apply_after`, `apply/3`, `{Module, :fun, args}` tuples such as RPC casts and scheduled jobs); `⇉` a call through a variable (`tool.run(input, ctx)`) reaching a behaviour's implementations (`via Tool`) or a module the calling file names as a value (`via a module value`).
- Entry points that converge on the same code fold into one line (`+4 more entries`). A function reached twice is drawn once; later rows say `↪ … (see above)`.
- `⚠ N`: an entry point outside the change also reaches this function: existing callers of code the change modified. Only the frame where they cross in is marked.
- `◆ key`: a string key written by one changed function and read by another, in another file (heuristic, from added lines only).
- `<CR>` opens any function: changed code (and anything else in a changed file) as a diff at the function, a removed function on the base side, and a function in an unchanged file as the plain file at that line; `]s` / `[s` in the diff step through the changed functions in stack order, and `gS` jumps from the function under the cursor to its row in the stack view (building the view first if needed); `<Tab>` folds any frame with what it calls (the fold column shows `▾` open and `▸` folded, a folded frame keeps its line and adds `··· N frames`; every level folds, `zM`/`zr` collapse or open a level across all stacks, and folds survive redraws); the diff shows the same marks as virtual text.
- `v` on a stack row marks its whole file reviewed (or unmarks it), as in the file list; every row of a reviewed file ends in `✓` (highlight `GHReviewStackReviewed`). A row in a file outside the change says so and does nothing.
- The files list opens on the left when the editor is at least `files_auto_width` (160) columns wide as the review opens, otherwise at the bottom (`files_position = "auto"`; it does not move when the editor is resized). `files_position = "left"` or `"bottom"` fixes it. `P` moves it between the bottom and the left for the rest of the session.
- After the change's own entry points come: changed functions with no callers found; other entry points into changed code, one row per place they cross in with the entries under it; compile-time module bodies; code reached only from tests.

The view needs the working tree to be the reviewed head: the working-tree scopes (not `commit`), or a PR opened with a checkout. Elixir is supported (needs the `elixir` tree-sitter parser). Lua support is basic: it follows `require`d modules and the file's returned table, but not functions passed around in tables (keymaps, callbacks), so callback-heavy Lua shows many entry points. Other files are listed under "Other changed files". Callers in test files are left out unless `stack.tests = true`, and the climb above changed code stops after `stack.max_context_hops` unchanged functions, so widely used helpers don't drag in the whole codebase.

## Quick start

```
:GHReview 123           Open PR #123
<CR>                    Open a file’s diff (unified; `gu` for side by side)
]t / [t                 Jump between review threads
gt                      View a thread
K                       Preview a thread (floating window)
gc                      Add a comment
gF                      Jump to the file with LSP (checkout only)
:GHReviewSubmit         Submit a review
:GHReviewClose          Close all review buffers
```

## Commands

| Command            | Description                                                   |
|--------------------|---------------------------------------------------------------|
| `:GHReview`        | Open a PR (auto-detect, by number, or by URL)                 |
| `:GHReviewFiles`   | Toggle the changed files list                                 |
| `:GHReviewToggle`  | Switch the open review's `view` (unified / side by side), `files` (list shown / hidden), `stack`, `tree` or `position`, from any window |
| `:GHReviewStart`   | Start a pending review (optional — `:GHReviewSubmit` works without it) |
| `:GHReviewSubmit`  | Submit a review (Comment / Approve / Request changes)         |
| `:GHReviewDiscard` | Discard the pending review and all its pending comments       |
| `:GHReviewClose`   | Close all review buffers and reset state                      |
| `:GHReviewScope`   | Switch scope: `pr`, `branch [base]`, `uncommitted`, `turn`, `commit [ref]` |
| `:GHReviewSend`    | Send comments to a running coding agent                       |
| `:GHReviewCopy`    | Copy the comments `:GHReviewSend` would send                  |
| `:GHReviewTurn`    | Mark the last-turn baseline now                               |
| `:GHReviewComments` | List every comment thread in the quickfix list, tagged (`[GitHub draft]`, `[agent · sent]`, `[on GitHub · resolved · base]`, ...); `<CR>`, `:cnext` / `:cprev` open each in the review, on its side. Kept current as comments change |
| `:GHReviewHelp`    | Show every key and command (`?` in the files list, `g?` in the diff) |

## Files list mappings

| Key       | Action                                     |
|-----------|--------------------------------------------|
| `<CR>`    | Open the file’s diff (`diff_view`: unified or side by side) |
| double-click | Same as `<CR>` on that row (`open_mouse`)  |
| `v`       | Toggle the file’s reviewed state, GitHub’s “Viewed” (on a folder: every file under it; in the stack view: the row’s file, all its frames) |
| `R`       | Refresh review threads from GitHub (local scopes: re-read git and comments, which also happens on its own, see below; a commit review re-resolves its ref) |
| `gf`      | Close the files list                       |
| `q`       | Close the files list                       |
| `S`       | Send comments to a coding agent            |
| `p` `b` `u` `t` `c` | Scope: PR / branch / uncommitted / last turn / pick a commit or range |
| `s`       | Toggle the stack view                      |
| `<Tab>`   | Fold or unfold a frame and what it calls (stack view), or a folder (tree; `zM`/`zr` work by level) |
| `a`       | Stack view: parameter names or the arity (`Quota.credits/2`) |
| `C`       | Stack view: compact rows (short module names, the file only when it changes) or full ones |
| `T`       | Toggle the flat list / folder tree (`files_view`) |
| `P`       | Move the list between the bottom and the left |
| `?`       | Show every key (files list, diff, comment buffer, commit list) and command |
| `gu`      | Switch the diff between side-by-side and unified |

## Diff mappings

| Key   | Action                                               |
|-------|------------------------------------------------------|
| `gt`  | Open the review thread at the cursor line             |
| `gc`  | Create a new comment (visual mode: multi-line)        |
| `gs`  | Create a suggestion (right buffer only, visual: range)|
| `]t`  | Jump to the next review thread                        |
| `[t`  | Jump to the previous review thread                    |
| `K`   | Preview the thread at cursor (floating window)        |
| `gf`  | Toggle the files list                                 |
| `gF`  | Go to file at cursor line (checkout only)              |
| `gR`  | Refresh the review (same as `R` in the files list)     |
| `q`   | Close the diff view                                   |

## Thread mappings

| Key      | Action                                        |
|----------|-----------------------------------------------|
| `Ctrl-S` | Submit the reply                              |
| `Ctrl-R` | Toggle resolved/unresolved                    |
| `q`      | Close the thread buffer                       |
| `Ctrl-Q` | Close the thread buffer (works in insert mode)|
| `Ctrl-X Ctrl-O` | Complete `@`-mention from thread participants |

## Signs and virtual text

| Sign | Meaning                          |
|------|----------------------------------|
| `CT` | Comment thread (blue): on GitHub, or already sent to the agent (local reviews) |
| `CR` | Resolved thread (green)          |
| `CP` | Pending (yellow): a draft not yet on GitHub, or a comment not yet sent to the agent (local reviews) |
| `CA` | Note for the agent only, never published to GitHub (PR reviews) |

In the files list, each row shows `[x]`/`[ ]` (viewed or not; `[~]` in a local scope: changed since you ticked it), `+N -N` lines changed, a change letter (`A` added, `M` modified, `D` deleted, `R` renamed, `C` copied) and `[N threads]` when the file has comments. `?` in any view shows this legend under "Markers".

Each sign is accompanied by virtual text at end-of-line showing the first comment’s author and a truncated body — giving at-a-glance context without opening the thread.

Anything not plainly on GitHub starts with where it goes, in its sign's colour: `→ agent` (agent notes, and every comment in a local review), `→ GitHub draft` (your draft thread), `+ note for agent` / `+ draft reply` (your note or draft reply on someone's GitHub thread), and `→ pending review` / `+ pending reply` (in a pending review on GitHub, seen only by you). Published GitHub comments keep the plain look.

Comment reactions are displayed as emoji with counts after each comment body in the thread buffer and floating preview.

### Where a comment goes

Every place a comment is written or shown says whether it goes to your coding agent or to GitHub:

- **Comment buffer banner.** The window's winbar names the destination of what you are writing, in a coloured bar that never scrolls away:

  | Banner | When | Highlight |
  |--------|------|-----------|
  | `AGENT NOTE · goes to the agent, never published` | PR, agent note (`ga`) | `GHReviewBannerAgent` (magenta) |
  | `GITHUB DRAFT · published with :GHReviewSubmit` | PR, draft (`pr_drafts = true`) | `GHReviewBannerDraft` (yellow) |
  | `PENDING REVIEW ON GITHUB · published with :GHReviewSubmit` | PR, `pr_drafts = false`, a pending review open | `GHReviewBannerDraft` |
  | `POSTS TO GITHUB ON SAVE` | PR, `pr_drafts = false` | `GHReviewBannerPost` (red) |
  | `FOR THE AGENT · sent with :GHReviewSend` | local reviews | `GHReviewBannerLocal` (links to the agent bar) |

  `(ga to switch)` follows when `ga` can switch it; on your own draft or note thread it can't, and the hint is left out. A resolved draft thread is left out of `:GHReviewSubmit`, so it reads `RESOLVED GITHUB DRAFT · not published while resolved` (and `[resolved draft]`, `→ resolved draft`).
- **Comment tags.** In the comment buffer and the `K` preview, each author line ends with a tag: `[on GitHub]`, `[pending review]`, `[GitHub draft]`, `[agent note]`, or in local reviews `[sent to agent]` / `[not sent]`, coloured like the signs.
- **Panels.** The first line of the send panel says `PASTED INTO THE AGENT, NOT SUBMITTED · nothing goes to GitHub`, the copy panel `COPIED TO THE CLIPBOARD · for the agent, not submitted to GitHub`, and the publish panel `PUBLISHED ON GITHUB · visible to everyone on the PR (u: pending, only you see it)`. The edit float's title names what you edit (GitHub draft, agent note, or comment for the agent).

Highlight groups (all `default = true`, so yours win): `GHReviewThread`, `GHReviewThreadResolved`, `GHReviewThreadPending`, `GHReviewThreadAgent` (signs, tags and end-of-line labels), `GHReviewVirtText` (end-of-line text), `GHReviewBannerAgent`, `GHReviewBannerDraft`, `GHReviewBannerPost`, `GHReviewBannerLocal` (banners: bold, reversed).

## `vim.ui` integration

All prompts (submit review, discard review, checkout, file reload) use `vim.ui.select` and `vim.ui.input`. Plugins like [dressing.nvim](https://github.com/stevearc/dressing.nvim) or [fzf-lua](https://github.com/ibhagwan/fzf-lua) that override these hooks will automatically provide their enhanced UIs.

## Statusline

```lua
require("gh_review").statusline()
```

Returns `""` when no review is active, or a summary like `PR #42 · reviewing · 4 threads`. Use it in lualine, heirline, or any statusline plugin.

## Lua API for your own maps

For global maps (e.g. under a `<leader>` prefix) that act on the open review from any window:

- `require("gh_review").is_open()`: whether a review is open.
- `require("gh_review").toggle(what)`: what `:GHReviewToggle` does; `what` is `"view"`, `"files"`, `"stack"`, `"tree"` or `"position"`.
- `require("gh_review").jump_thread(dir)`: next (`1`) or previous (`-1`) thread, like `]t` / `[t`, from a review diff pane.
- `require("gh_review").comments()`: what `:GHReviewComments` does.

The last three only print a message when no review is open (or, for `jump_thread`, outside a diff pane). The commands (`:GHReviewScope`, `:GHReviewSend`, ...) cover the rest; `:GHReviewScope <scope>` opens that scope when no review is open and switches the open one otherwise.

## Comparison with other plugins

| Feature                          | gh-review.nvim      | [gh-review.vim][]   | [ghlite.nvim][]     | [gh.nvim][]         | [octo.nvim][]       |
|----------------------------------|---------------------|---------------------|---------------------|---------------------|---------------------|
| **Platform**                     | Neovim 0.10+        | Vim 9.0+            | Neovim 0.10+        | Neovim              | Neovim 0.10+        |
| **PR review: side-by-side diff** | Yes                 | Yes                 | Via diffview.nvim   | Yes                 | Yes                 |
| **PR review: comments/threads**  | Yes                 | Yes                 | Yes                 | Yes                 | Yes                 |
| **PR review: code suggestions**  | Yes                 | Yes                 | No                  | No                  | Yes                 |
| **PR review: submit review**     | Yes                 | Yes                 | Yes                 | Yes                 | Yes                 |
| **PR review: resolve threads**   | Yes                 | Yes                 | No                  | Yes                 | Yes                 |
| **PR review: thread signs**      | Yes (+ virtual text)| Yes (+ virtual text)| As diagnostics      | No                  | No                  |
| **Editable diff buffers**        | Yes                 | Yes                 | No                  | Yes (via checkout)  | No                  |
| **External change detection**    | Yes                 | Yes                 | No                  | No                  | No                  |
| **Fork PR push tracking**        | Yes                 | Yes                 | No                  | Yes                 | No                  |
| **PR listing/browsing**          | No (non-goal)       | No (non-goal)       | Yes                 | Yes                 | Yes                 |
| **Merge PRs**                    | No (non-goal)       | No (non-goal)       | Yes                 | No                  | Yes                 |
| **Labels/assignees/reviewers**   | No (non-goal)       | No (non-goal)       | No                  | No                  | Yes                 |
| **GitHub Issues**                | No (non-goal)       | No (non-goal)       | No                  | Yes                 | Yes                 |
| **Notifications**                | No (non-goal)       | No (non-goal)       | No                  | Yes                 | Yes                 |
| **Discussions**                  | No (non-goal)       | No (non-goal)       | No                  | No                  | Yes                 |
| **Actions/Workflows**            | No (non-goal)       | No (non-goal)       | No                  | No                  | Yes                 |
| **Reactions**                    | No (non-goal)       | No (non-goal)       | No                  | No                  | Yes                 |
| **Dependencies**                 | `gh` CLI            | `gh` CLI            | `gh` CLI            | `gh` CLI, litee.nvim| `gh` CLI, plenary.nvim, picker |

[gh-review.vim]: https://github.com/gh-tui-tools/gh-review.vim
[ghlite.nvim]: https://github.com/daliusd/ghlite.nvim
[gh.nvim]: https://github.com/ldelossa/gh.nvim
[octo.nvim]: https://github.com/pwntester/octo.nvim

## Documentation

See `:help gh-review` for full documentation.

See [DESIGN.md](DESIGN.md) for architecture and implementation details.
