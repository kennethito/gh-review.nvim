# gh-review.nvim Design

## Overview

gh-review.nvim is a Neovim 0.10+ plugin for reviewing GitHub pull requests entirely within Neovim. It is the Neovim counterpart to [gh-review.vim](https://github.com/gh-tui-tools/gh-review.vim); the two plugins share a common design, each implemented idiomatically for its editor. gh-review.nvim provides side-by-side diffs, review thread viewing and commenting, commit suggestions, and review submission — all driven by the `gh` CLI and the GitHub GraphQL/REST APIs.

### Scope

The goal of this plugin is to provide the simplest means possible for performing GitHub PR reviews. Anything beyond that is a non-goal — for example, providing any means for dealing with GitHub Issues, Notifications, Discussions, or Actions/Workflows, or even providing any means for other PR-related tasks such as browsing lists of PRs or managing labels, assignees, or requested reviewers. The user is expected to perform those tasks using other tooling.

This plugin is intentionally targeted at the use case where a user has already identified a specific PR or PR branch they are ready to review.

### Shared design

[gh-review.nvim](https://github.com/gh-tui-tools/gh-review.nvim) and [gh-review.vim](https://github.com/gh-tui-tools/gh-review.vim) are parallel implementations of a single design, each using its editor’s native APIs. The UX features — virtual text indicators, floating thread preview, help discovery, better prompts, a statusline component, `@`-mention completion, and a context bar — were designed once and implemented in both plugins simultaneously.

Where they differ is in the APIs they call, not in what the user sees:

| Feature | Neovim | Vim |
|---------|--------|-----|
| Thread indicators | Extmarks with `virt_text` | `prop_add()` virtual text |
| Signs | Extmarks with `sign_text` | `sign_define`/`sign_place` |
| Floating preview | `nvim_open_win(relative=“cursor”)` | `popup_atcursor()` |
| Keymap discovery | `desc` fields (which-key.nvim) | `g?` popup help card |
| Prompts | `vim.ui.select`, `vim.ui.input` | `popup_menu()`, `confirm()` |
| Context bar | `vim.wo.winbar` | Window-local `&statusline` |
| Async | `vim.system()` + `vim.schedule()` | `job_start()` + `timer_start(0, ...)` |
| Omnifunc | Module-local function | Global `def g:GHReviewThreadOmnifunc()` |

#### Configuration parity

Configuration is Neovim-only. gh-review.nvim gained an optional `setup()` in response to [issue #5](https://github.com/gh-tui-tools/gh-review.nvim/issues/5); gh-review.vim has no equivalent. A port needs a `g:gh_review_config` dictionary using identical key names, the same three fold states, and the same single-declaration-drives-apply-and-teardown structure.

Two asymmetries make it more than a transcription. gh-review.vim binds `]f` and `[f` for next/previous file and `g?` on all three surfaces for its help popup, none of which exist on the Neovim side, so it needs its own action names for them. And it currently has no keymap teardown at all, where the Neovim side must remove buffer-local mappings from checked-out real files that survive the diff.

### Dependencies

The plugin uses only what Neovim 0.10 provides out of the box — no nvim-treesitter, no LSP configuration, no picker plugins, no UI frameworks, no async libraries. The sole external dependency is the `gh` CLI. Diff buffers use `syntax=` (not `filetype=`) specifically to avoid triggering FileType autocmds that would attach LSP clients, linters, and treesitter highlighting to ephemeral review buffers. Core `vim.treesitter` is used in exactly one place, to keep the two diff panes highlighted alike; it attaches a highlighter and nothing else, and is part of Neovim rather than a plugin dependency. This is a deliberate choice to keep both the implementation and the user experience as minimal and straightforward as possible — just what’s needed to get the job done.

## Workflows

The plugin is designed around two main workflows that reflect different user roles and intent.

### Checkout workflow

The user is in a clone of the PR’s repo (or has already checked out the PR branch). They run `:GHReview` with no argument, `:GHReview <number>`, or `:GHReview <URL>` where the URL refers to the same repo.

- If the user is already on the PR branch (detected by comparing the current branch name against the PR’s head ref), the plugin skips straight to loading the UI with no checkout prompt.
- If the user is on a different branch but the repo matches, the plugin prompts: “Check out branch feature-x? (Y/n)”. On “Yes”, the branch is fetched via `git fetch origin pull/N/head` and checked out with `git checkout -B`. Push tracking is configured automatically (origin for same-repo PRs; a new remote for fork PRs, matching the SSH/HTTPS protocol of origin).
- If the user declines the checkout, or the checkout fails (e.g., dirty working tree), the plugin falls back to the no-checkout workflow below.
- When checked out, the right/head diff buffer is **editable** — the user can modify files locally and save with `:w`, which writes directly to the working tree. The user can `git push` to push changes back to the PR branch.

### No-checkout workflow

The user may not be in the repo’s clone directory at all, or may be reviewing a PR from a different repo. They run `:GHReview <URL>` where the URL refers to a different repo than the current working directory. This workflow also activates as a fallback when the user declines a checkout or when a checkout fails.

- The plugin detects that the URL’s owner/repo does **not** match the local origin remote (or there is no git repo at all). No checkout is offered or attempted.
- All diff content is fetched via `git show` (falling back to GraphQL blob queries if the ref is not available locally).
- The right/head diff buffer is **read-only** (`buftype=nofile`, `nomodifiable`).
- The user can still add comments, commit suggestions, and manage reviews through the GitHub API.

The checkout workflow is typically used by a project maintainer reviewing a contributor’s PR — they check out the branch so they can make edits, commit fixes, and push directly. The no-checkout workflow is more typical of a non-maintainer reviewer who only needs to read the diff and leave comments.

### What differs between the workflows

| Capability                       | Checkout        | No checkout |
|----------------------------------|-----------------|-------------|
| Right/head buffer                | Editable (`buftype=acwrite`) | Read-only |
| `:w` writes to working tree      | Yes             | No          |
| External change detection        | Yes (mtime tracking) | N/A    |
| Push changes to PR branch        | Yes (`git push`) | No         |
| Jump to file from diff (`gF`)    | Yes             | No          |
| Add review comments              | Yes             | Yes         |
| Commit suggestions (`gs`)        | Yes             | Yes         |
| Resolve/unresolve threads        | Yes             | Yes         |
| Start/submit/discard reviews     | Yes             | Yes         |

The `state.is_local_checkout()` flag controls this distinction. It is set to `true` when the branch is checked out (or was already checked out), and `false` otherwise. `setup_diff_buffer()` checks this flag to decide whether the right buffer is editable or read-only.

## Architecture

### Module structure

```
plugin/gh_review.lua          Entry point: commands, highlights, fold guard
lua/gh_review/
  init.lua                    Top-level orchestration (open, close, review lifecycle)
  config.lua                  User configuration: defaults, validation, keymap and fold helpers
  api.lua                     Async wrapper around the gh CLI
  graphql.lua                 GraphQL query/mutation constants
  state.lua                   Centralized state management
  files.lua                   Changed files list buffer
  diff.lua                    Side-by-side diff view with extmarks and virtual text
  thread.lua                  Thread/comment buffer for viewing and replying
  destination.lua             Where a comment goes (agent or GitHub): banner, tags, labels
  comments.lua                `:GHReviewComments`: every thread in a quickfix list, routed into the review, kept current
  local_git.lua               Git queries for local scopes: bases, snapshots, changed files, commit refs
  local_store.lua             Local-scope comments, saved per branch (commit reviews: one file) in the git directory
  commits.lua                 Commit scope: titles and labels, the commit list (one commit or a range)
  turn.lua                    Last-turn baseline: herdr watcher and fallback refs
  agent.lua                   Formats comments and sends them to a coding agent
  help.lua                    `?` float: each surface's mapped keys (from its ACTIONS) and the commands
  unified.lua                 Unified diff drawn on the head buffer: hunks, highlights, removed virt_lines, folds
  pr_drafts.lua               PR comments kept locally; merged into GitHub threads; published as one review
  stack/build.lua             Stack generator: diff -> changed functions -> callers -> groups
  stack/rows.lua              Flattens the stack graph into rows, each subtree drawn once
  stack/view.lua              Async build, rendering into the files list, diff notes, ]s/[s
  stack/lang/elixir.lua       Elixir adapter: definitions and calls from tree-sitter
  stack/lang/lua.lua          Lua adapter (fixture language for the tests)
syntax/
  gh-review-files.vim         Syntax highlighting for the files list
  gh-review-thread.vim        Syntax highlighting for the thread buffer
```

### State management (`state.lua`)

All plugin state lives in module-local variables in `state.lua`, accessed through exported getter/setter functions. This includes:

- **PR metadata**: id, number, title, state, base/head refs and OIDs, head repository owner/name (guarded against `vim.NIL` for deleted forks), merge base OID.
- **Repo info**: owner and name, detected from `git remote get-url origin` or provided via URL argument.
- **Changed files**: list of tables with path, additions, deletions, changeType.
- **Review threads**: indexed by thread ID in a table. Threads are the central data structure — they drive sign placement, files list thread counts, and the thread buffer content.
- **Buffer/window IDs**: files list, left diff, right diff, thread buffer and window.
- **UI state**: current diff path, local checkout flag, pending review ID.

An `ns` namespace (via `nvim_create_namespace`) is exported for extmarks used by `diff.lua` for sign placement and virtual text.

`get_participants()` extracts unique, sorted `author.login` values from all thread comments, used by the thread buffer’s omnifunc for `@`-mention completion.

A `get(t, key, default)` helper handles `vim.NIL` (which `vim.json.decode()` produces for JSON null) by treating it as equivalent to `nil` when checking for missing values.

`reset()` clears everything, called by `:GHReviewClose`.

### Async API layer (`api.lua`)

All external commands run asynchronously via `vim.system()`:

- **`run_cmd_async(cmd, callback)`**: runs an arbitrary command. Callback receives `(stdout, stderr, exit_status)`.
- **`run_async(cmd, callback)`**: prepends `"gh"` to the command. Callback receives `(stdout, stderr)`.
- **`graphql(query, variables, callback)`**: builds the `gh api graphql` command with `-f`/`-F` flags (string vs. JSON), runs it, parses the response, checks for GraphQL errors, and calls back with the parsed table.

All callbacks are wrapped in `vim.schedule()` to ensure Neovim API calls run on the main thread (required by Neovim’s event loop — calling `nvim_*` functions from a `vim.system()` on_exit callback without scheduling would error).

### GraphQL queries (`graphql.lua`)

Constants for all API operations, using `[[ ]]` multiline string literals:

- `QUERY_PR_DETAILS`: fetches PR metadata, files (first 100), review threads (first 100) with comments (first 50), and pending reviews.
- `QUERY_REVIEW_THREADS`: lighter query for refreshing threads only.
- Mutations for: starting a review, submitting a review, creating and submitting a review in one step, adding a thread, replying to a thread, resolving/unresolving threads, deleting a review.

### Opening a PR (`init.lua: open()`)

The `open()` function orchestrates the full startup sequence:

1. **Parse input**: accepts a PR number, a full GitHub PR URL, or nothing (auto-detect from current branch via `gh pr view`). URLs are parsed with Lua patterns to extract owner, repo name, and PR number.

2. **Determine repo**: if a URL specifies a repo, use it; otherwise detect from `git remote get-url origin`. Sets `should_checkout` based on whether the URL’s repo matches the local origin.

3. **Fetch PR details**: GraphQL query for metadata, files, threads. Response is validated before use (guards against missing/empty data).

4. **Checkout decision**:
   - If already on the PR branch — skip straight to loading the UI.
   - If local repo matches — prompt to check out.
   - If different repo or user declines — set `is_local_checkout = false`.

5. **Checkout sequence** (when proceeding):
   - `git fetch origin pull/N/head` (via `run_cmd_async`)
   - `git checkout -B <branch> FETCH_HEAD` (via `run_cmd_async`)
   - `setup_push_tracking()` configures the branch’s remote and merge ref.
   - `load_ui()` is called only **after** checkout completes (or fails), not in parallel with it.

6. **Load UI**: `fetch_merge_base()` then `files.open()`.

### Merge base resolution (`fetch_merge_base()`)

Determines the correct merge base for accurate diffs:

1. Try `git merge-base origin/<base> origin/<head>` locally.
2. If that fails, fall back to the REST API compare endpoint.
3. If both fail, use the base OID as a last resort (with a warning that the diff may be inaccurate).

Doing this after checkout is intentional — the fetch brings down the refs, making the local `git merge-base` more likely to succeed.

### Push tracking (`setup_push_tracking()`)

Configures `git push` to work correctly after checkout:

- **Same-repo PRs**: sets the branch’s remote to `origin`.
- **Fork PRs**: adds a remote for the fork (named after the fork owner), matching the SSH/HTTPS protocol of `origin`. Sets the branch’s remote to the fork remote and merge ref to the fork’s branch.

Each git command checks exit status and warns on failure.

### Files list (`files.lua`)

A bottom split showing changed files with diff stats and thread counts:

```
https://github.com/owner/repo/pull/123: Fix the widget
Files changed (3)

  +12 -3   M  src/main.rs         [2 threads]
  +45 -0   A  src/new_file.rs
  +0  -22  D  src/old_file.rs
```

- Opens in a `botright` split, 12 lines high, with `winfixheight`, or a `topleft vsplit` 50 wide with
  `winfixwidth` on the left (`files_size`). `files_position = "auto"` (the default) settles on left when
  `vim.o.columns >= files_auto_width` (160) as the list is first created in a review
  (`config.resolve_files_position`), and keeps that until the review closes (`init.close_silently` calls
  `config.forget_files_position`), so a resize never moves it. Everything else asks
  `config.files_position()`, which is always "left" or "bottom". `P` writes the flipped concrete value
  into `config.options.files_position`, so it holds for the session.
- Defaults: `diff_view = "unified"`, `files_view = "tree"`. Tests written against the side-by-side diff
  and the flat bottom list pin those with `config.setup(h.classic({ ... }))` (`test/helpers.lua`).
- Buffer type is `nofile` with `bufhidden=hide` (content survives when the window is closed and reopened via toggle).
- `<CR>` opens the side-by-side diff for the file under the cursor.
- `R` refreshes threads from GitHub and rerenders.
- `q` / `gf` closes the files list.
- When the files list closes, `wincmd =` equalizes window heights, then a scroll nudge (`Ctrl-E` / `Ctrl-Y`) in each diff window forces scrollbind viewports to update.

### Side-by-side diff (`diff.lua`)

Two vertically split buffers in Neovim’s native diff mode:

- **Left buffer** (`gh-review://LEFT/<path>`): base version at the merge base commit. Always read-only.
- **Right buffer** (`gh-review://RIGHT/<path>`): head version at the PR’s head commit. Editable when `is_local_checkout` is true; read-only otherwise.

#### Content fetching

File content is fetched asynchronously, with a two-step fallback:

1. `git show <ref>:<path>` via `vim.system()` (fast, works when refs are available locally).
2. GraphQL blob query via the GitHub API (works for cross-repo reviews where refs aren’t local).

Both sides are fetched in parallel. `show_diff()` is called via `vim.schedule()` once both complete.

#### Editable buffers (checkout workflow)

When `is_local_checkout` is true, the right buffer is set up with:

- `buftype=acwrite` — Neovim delegates `:w` to the `BufWriteCmd` autocmd.
- `BufWriteCmd` calls `write_buffer()`, which:
  - Writes buffer content to the working tree via `vim.fn.writefile()`.
  - Updates the stored mtime to prevent false external-change detection.
  - Echoes a confirmation message matching Neovim’s native format.
- `FocusGained` / `BufEnter` / `CursorHold` autocmds call `check_external_change()`, which:
  - Compares the file’s current mtime against the stored mtime.
  - If changed, prompts the user to reload.
  - On reload, updates buffer content, runs `diffupdate`, and redraws.

#### Syntax highlighting

`setup_diff_buffer()` sets `syntax=<lang>` based on the file extension, using `syntax=` instead of `filetype=` to avoid triggering FileType autocmds (which would cause LSP/linter plugins to attach). A map covers common extensions; unrecognized extensions fall through to the extension name itself.

That map holds Vim syntax names, not treesitter languages: `tsx` maps to `typescriptreact` where the parser is `tsx`, and `cs` maps to `cs` where the parser is `c_sharp`.

On a local checkout the head buffer is a real file opened with `:edit`, so it has a filetype and Neovim starts treesitter on it, while the base buffer is a scratch buffer carrying only `syntax=`. The two panes would then render identical code through different engines — `@keyword` against `Statement`, `@comment` against `Comment` — which reads as the diff itself being wrong. Because it takes a checkout to happen at all, the symptom looks intermittent.

`sync_highlighting()` mirrors whatever the head pane resolved onto the base pane, asking that buffer for its own `parser:lang()` rather than mapping the extension a second time. When the head pane has no treesitter highlighter it does nothing, so installs that never start treesitter keep both panes on regex syntax loaded from the same syntax file. `vim.treesitter.start()` fires no FileType autocmd, so the scratch buffer still never attracts LSP clients or linters, and it clears `syntax` itself so the base pane is not highlighted twice.

#### Concealing

Syntax concealing (e.g., hiding markdown link URLs) works when `conceallevel` is set and the syntax file defines `conceal` rules. In practice, `foldmethod=diff` with closed folds can sometimes prevent concealing from rendering until folds are cycled.

`show_diff()` works around this by deferring a fold cycle after the initial render: open all folds (`zR`), force a `redraw`, then re-close all folds (`zM`). The redraw between open and close is essential — without it, the workaround has no effect. This runs via `vim.defer_fn(..., 50)` to let the initial diff render complete first. It runs only when folds will actually be closed, since with folds open or disabled there is nothing to repair and the closing `zM` would fight the user.

`:diffthis` sets `foldmethod=diff` itself, along with `foldcolumn`, `scrollbind`, and `cursorbind`. The plugin therefore never sets `foldmethod`; it applies `foldenable` and `foldlevel` after `:diffthis`, which is the only point after which they persist. Disabling folding means setting `foldenable=false` — declining to set `foldmethod` would have no effect at all.

#### Fold guard

Plugins (LSP, linters) may asynchronously override `foldmethod` on diff buffers. A global `OptionSet` autocmd in `plugin/gh_review.lua` restores `foldmethod=diff` at the configured fold level whenever it changes on buffers marked with `vim.b.gh_review_diff`, and likewise restores `foldenable`. Both stand down entirely when the user has set `fold = false`: fighting for an option the user asked the plugin to leave alone is the bug, not the feature.

Note that `OptionSet` does not fire during startup, and `test/run.sh` runs each suite via `nvim -c "luafile ..."`, which executes during startup. The guard tests therefore drive the registered callback with `nvim_exec_autocmds` rather than relying on automatic triggering.

#### Extmarks and virtual text

Review threads are indicated via extmarks (replacing the legacy `sign_define`/`sign_place` API):

- `CT` (blue, `GHReviewThread`) — normal thread (last comment state is `COMMENTED`).
- `CR` (green, `GHReviewThreadResolved`) — resolved thread.
- `CP` (yellow, `GHReviewThreadPending`) — thread with a pending review comment.

Each extmark also carries virtual text at end-of-line showing the first comment’s author and a truncated body (up to 60 characters), highlighted with `GHReviewVirtText` (dim italic). This gives at-a-glance context without opening the thread. A thread not plainly on GitHub gets a coloured label first (`→ agent`, `→ GitHub draft`, `+ note for agent`, `+ draft reply`, `→ pending review`), from `destination.lua`, which also gives the comment buffer's winbar banner and each author line's tag, so every surface agrees on where a comment goes.

`place_signs()` iterates threads for the current file and places extmarks on the appropriate side (left or right buffer) at the thread’s line number. For outdated threads where `line` is null, it falls back to `originalLine`.

`refresh_signs()` clears the namespace and replaces all extmarks for the current diff path.

#### Floating thread preview

The `K` keymap opens a floating window (`nvim_open_win` with `relative="cursor"`, `border="rounded"`) showing the full thread content at the cursor line. The preview is read-only and closes on `q`, `<Esc>`, or `BufLeave`. Only one preview can be open at a time. This is lighter than `gt` — no split, no reply area.

#### Winbar

Both diff windows display a winbar showing `PR #N · path · base/head (short OID)`, providing persistent context about what’s being reviewed. The head window's winbar also ends with a greyed `g? help` (the configured key; omitted when disabled).

#### Keymaps

All keymaps include `desc` fields, making them discoverable via which-key.nvim and `:map`.

| Key   | Action                                              |
|-------|-----------------------------------------------------|
| `gt`  | Open thread at cursor line                          |
| `gc`  | Create new comment (visual mode: multi-line)        |
| `gs`  | Create suggestion (right buffer only, visual: range) |
| `]t`  | Jump to next thread sign                            |
| `[t`  | Jump to previous thread sign                        |
| `K`   | Preview thread at cursor (floating window)          |
| `gf`  | Toggle the files list                               |
| `gF`  | Go to file at cursor line (checkout only)           |
| `q`   | Close the diff view                                 |

### Thread buffer (`thread.lua`)

A horizontal split at the bottom for viewing and replying to threads:

```
 GITHUB DRAFT · published with :GHReviewSubmit  (ga to switch)     <- winbar
Thread on src/main.rs:42  [Active]
────────────────────────────────────────────────────────────
  42 + │ let x = foo();
────────────────────────────────────────────────────────────

alice (2025-01-15): [on GitHub]
  Looks good

── Reply below (Ctrl-S to submit, Ctrl-R to resolve, Ctrl-Q to cancel, g? help) ──

```

#### Layout

- Opens in a `botright` split, 15 lines high, with `winfixheight`.
- The header area (everything above the reply separator) is **read-only**, enforced by a `CursorMoved`/`CursorMovedI` autocmd that toggles `nomodifiable` based on cursor position relative to `vim.b.gh_review_reply_start`.
- The reply area (below the separator) is editable.
- Buffer type is `acwrite` so `:w` submits the reply.

#### Code context

The thread buffer shows the code line(s) being commented on, pulled from the left or right diff buffer depending on the thread’s `diffSide`. Lines are prefixed with `+` (right/head) or `-` (left/base) and the line number. Multi-line threads show the full range from `startLine` to `line`.

#### Submitting replies

Three paths depending on context:

1. **New thread**: `addPullRequestReviewThread` mutation. If a pending review is active, the thread is attached to it.
2. **Reply with active review**: `addPullRequestReviewComment` mutation using the pending review ID.
3. **Standalone reply** (no pending review): first tries the REST API (`POST .../comments/<id>/replies`). If that fails (e.g., node ID not accepted), falls back to creating a temporary review, adding the comment, and immediately submitting it as `COMMENT`.

#### Keymaps

| Key      | Action                                       |
|----------|----------------------------------------------|
| `Ctrl-S` | Submit reply (works in normal and insert mode) |
| `Ctrl-R` | Toggle resolved/unresolved                   |
| `q`      | Close thread buffer                          |
| `Ctrl-Q` | Close thread buffer (works in insert mode)   |

#### @-mention completion

The thread buffer sets `omnifunc` to a custom function that completes `@`-mentions from thread participants. `state.get_participants()` provides the candidate list. Users trigger completion with `Ctrl-X Ctrl-O` (standard Neovim omni-completion).

#### Reactions

Comment reactions from GitHub are displayed after each comment body as emoji with counts (e.g. 👍 3  🎉 1). The `reactionGroups` field is fetched in the GraphQL queries and rendered by `format_reactions()` in both `thread.lua` (thread buffer) and `diff.lua` (floating preview). Reactions are read-only.

### Statusline component

`require("gh_review").statusline()` returns an empty string when no review is active, or a summary like `PR #42 · reviewing · 4 threads`. Users can integrate this into their statusline plugin (lualine, heirline, etc.).

### Comments list (`comments.lua`)

`:GHReviewComments` (`require("gh_review").comments()`) puts every thread of the open review in a quickfix list titled "gh-review comments": one item per thread, sorted by path, line, side, id; the text is `destination.thread_tag()` (the same words as the comment tags and end-of-line labels, plus `resolved`, `outdated`, `base`) and the first comment's first line, with `(+N replies)`.

Jumps go through the review, never to a plain file: a base-side comment's line is an old line number, and commit and PR scopes show the head in a scratch buffer. So every item points at one hidden scratch "router" buffer (named `[gh-review comments]`, outside the `gh-review://` namespace that close wipes and autorefresh watches), shows its path through the item's `module`, and carries `{ path, line, side, id }` in `user_data`.

- `<CR>` is mapped in every quickfix buffer (`FileType qf`). When the current list is ours and the window is not a location list, it sets the list's index, leaves the quickfix window and calls `diff.open(path, { line, side })`; otherwise it replays the builtin `<CR>`.
- `:cc`, `:cnext`, `:cprev` (`]q` / `[q`) have no event of their own, so they load the router into a window. Its `BufEnter` schedules `route()` (after the jump has set the cursor): the window gets its previous buffer back, or, when that was a scratch pane (`bufhidden=wipe`, gone as the router replaced it), the window closes and `show_diff` rebuilds the panes; then the current entry opens as above. A quickfix buffer as the previous one counts as nothing to put back: from the list window Vim splits a new window for the jump, whose alternate buffer is the list. From a comment buffer with unsaved text Vim itself refuses the jump (E37, `bufhidden=wipe`), and the text stays. Head-side entries in working-tree scopes go the same way rather than to the real file, so every scope and side has one path.

The list is ours by id. Re-running replaces it in place (`setqflist({}, "r", { id = ... })`) and moves to it in the stack with `:colder` / `:cnewer`. `state.set_threads()` and `state.set_thread()`, the only writers of the thread table, call `state.on_threads_changed`, which comments.lua sets: while the list is still in the stack it is rebuilt once on the next tick, keeping the current entry on the same thread, without opening it or making it current. Comment saves, resolves, sends, `refresh_threads`, `reload_local` and scope switches all arrive that way. `close_silently()` empties the list (`state.reset()` bypasses the hook); it stays in the stack and refills when a review opens.

### `vim.ui.select` / `vim.ui.input`

All user prompts (submit review action, review body, discard confirmation, checkout confirmation, external file change reload) use `vim.ui.select` and `vim.ui.input` instead of `vim.fn.inputlist()` / `vim.fn.input()`. This means plugins like dressing.nvim or fzf-lua that override `vim.ui` hooks will automatically provide their enhanced UIs for these prompts.

### Review lifecycle

- **`:GHReviewStart`**: creates a pending review via `addPullRequestReview`. All subsequent comments and replies are attached to this review. This is optional — `:GHReviewSubmit` works without it.
- **`:GHReviewSubmit`**: prompts for action (Comment / Approve / Request changes) and optional body. If a pending review is active, submits it via `submitPullRequestReview`. If no pending review exists, creates and submits a review in one step via `addPullRequestReview` with an `event` parameter.
- **`:GHReviewDiscard`**: prompts for confirmation, then deletes the pending review and all its pending comments via `deletePullRequestReview`.

If a pending review already exists on the PR (from a previous session or the GitHub web UI), it is detected during `set_pr()` and reused.

### Window management

Closing the files list or thread buffer frees vertical space. The plugin:

1. Calls `wincmd =` to equalize window heights.
2. Visits each diff window and performs a scroll nudge (`Ctrl-E` / `Ctrl-Y`) to force Neovim to recompute the visible area in scrollbind/diff mode. Without this nudge, the viewport shows blank space where the closed window was.

`:GHReviewClose` tears down everything: closes the thread buffer, diff view, and files list; wipes all `gh-review://` buffers; resets state.

## Local scopes

`state.scope` is `"pr"` or a local scope: `"branch"`, `"uncommitted"`, `"turn"`, `"commit"`. `init.set_scope()`
switches between them, and `:GHReview {scope}` opens one. A local scope fills the same state a PR does,
so the files list, diff, signs, thread buffer, and navigation work unchanged:

- `state.set_local()` sets `changed_files` (shaped like the GraphQL files, plus `previousPath` for
  renames), `merge_base_oid` (the scope's base), and `is_local_checkout = true`, so the head pane is the
  real file (except in the commit scope, below).
- The working tree side is a tree object from `local_git.snapshot()`: `git add -A` and `write-tree`
  into a temp copy of the index (`GIT_INDEX_FILE`). Untracked files count, and the real index is never
  touched.
- Threads come from `local_store` in the GitHub shape. A comment's `pullRequestReview.state` is
  `PENDING` until sent, then `COMMENTED`, so the existing `CP`/`CT` signs mean unsent/sent. Each thread
  also keeps `anchor` (the lines it covered) for quoting, and `left_base` for left-side comments, which
  show only against that base.
- `init.reanchor()` moves right-side threads with their code when the file changes (an agent's edits):
  to the match of `anchor` nearest the saved line, or `isOutdated` when it's gone. It applies on load,
  before sending, and after a reply or resolve; the store keeps the original positions.
- Viewed marks: `data.viewed[viewed_key][path]` holds the file's fingerprint when it was ticked,
  `"<base blob>:<head blob>"` (all zeros for the missing side of an added or deleted file; a rename's
  base is its old path's blob), which `local_git.changed_files` reads from `git diff --raw --no-abbrev`
  in the call that lists the files, so no extra process. On each load, `local_store.reconcile_viewed`
  removes marks whose fingerprint differs from the current one (saving once, only on a change) and
  upgrades a legacy `true` to the current fingerprint. Marks on files outside the diff are kept, so a
  file that comes back with the same diff is still viewed. The unticked paths go to
  `state.set_local(changed_since_viewed)`, which keeps them per review (root, branch, viewed key) for
  the Neovim session (`state.reset()` keeps them) until the file is ticked again or leaves the diff, and the files list shows them as
  `[~]` (a folder row too, when one under it is). A file changed and then reverted stays unticked,
  since its mark is gone. Skipped when the scope has no base (turn without a baseline).
- Refresh (`R` in the files list, `gR` in a diff, and a turn ending) runs `init.reload_local()`: files,
  threads, and signs update in place, keeping an open comment draft, the diff, and the cursor. Only a
  moved base reopens the diff.
- `autorefresh.lua` also calls it, with `only_if_changed`, on FocusGained, on entering a review window
  from a non-review one (WinEnter/BufEnter, for terminals without focus reporting) and on BufWritePost
  of a file under the repo root. `load_local` keeps the snapshot's tree oid in `local_info.tree`; a reload
  whose tree, base oid, branch and arg match what is loaded returns before touching state, so nothing
  redraws. The tree is still computed each time (`git add -A` into the temp index), which is the cost.
  Events share one trailing 500 ms timer. A reload due in insert, replace or cmdline mode is held and
  re-requested on InsertLeave/CmdlineLeave. The autocmds live in the `GHReviewAutoRefresh` group, created
  by `set_scope` and deleted in `close_silently`; handlers also check `is_working_tree()` so a PR or commit
  review is never touched. Options: `auto_refresh = { focus, save }`.
- `reload_guard.lua`: `setup_diff_buffer` marks every real-file head buffer (split and unified, and files
  reached by `diff_follow`) once, with buffer-local autocmds in the `gh_review_reload_guard` group that
  live as long as the buffer. Every BufReadPost after the mark is a reload (`:checktime` with 'autoread',
  `reload_local`'s `checktime`, `:e!`; FileChangedShellPost only follows the first kind), and records
  `undotree().seq_cur`, the undo state the reload produced ('undoreload' keeps it as an undo step), with
  `os.time()`. BufWritePre asks (`M.confirm`, a seam for tests) when that state is not on the path from
  the root to `seq_cur`: the path is found by walking `undotree().entries`, where an entry's `alt` list
  branches off the entries before it, since seq numbers alone say nothing across branches. State 0 is
  everyone's ancestor, so with no reload nothing asks. The check is a Vim script command (`if
  !v:lua...allow_write(...) | throw ... | endif`), because only a Vim script exception aborts a write from
  BufWritePre: an error from a Lua callback is reported and the write goes ahead (typed `:w`,
  `<cmd>w<cr>` and `:wa` alike). Confirming forgets the reload. Option: `reload_guard`.

### Commit scope

`"commit"` reviews one commit or a range with no working tree involved (`commits.lua`, and
`local_git.resolve_commit()`). It is a local scope for everything that does not touch the head side, and
a no-checkout PR for the head side that does:

- `local_git.resolve_commit()` turns the argument into full shas: a single ref is compared with its first
  parent (the empty tree for a root commit; a merge commit shows what it brought in over its first
  parent); `A..B` compares B with A itself, `A...B` with their merge base; a missing side is `HEAD`. A ref
  starting with `-` is refused before it reaches git. The result (`kind`, `base`, `head`, `count`,
  `subject`, `key`) is kept in `local_info.commit`, with the argument as typed in `local_info.arg`.
  `key` is `<base>..<head>`: one identity for the compared pair, used for comments and viewed marks, so a
  commit and the range `parent..commit` are the same review and no two reviews share one.
- `state.set_local()` is given `head_oid`, so `is_local_checkout` is false (it is true exactly when no
  `head_oid` is given, so leaving a commit for another scope resets both). `diff.fetch_contents` then
  reads the head from `git show <head>:<path>` into a read-only scratch buffer, the path a no-checkout PR
  already takes, for both the side-by-side and the unified view (`unified.render` only needs a buffer).
  Things that need the working tree are guarded by the same flag: `gF` and the stack view
  (`view.unavailable()`) give a reason for the commit scope; there is no filetype on the scratch buffer,
  so no LSP.
- Comments: each thread is tagged with `commit` (the key) and `commit_label` ("commit abc1234 (subject)",
  or "commits A..B (lines as of B)"). `local_store.threads_for`, `unsent` and `discard_unsent` take the
  key: a commit review sees only its own threads, either side, and every other scope none of them.
  Commit threads live in their own file, `<git-common-dir>/gh-review/commits/reviews.json`, since a commit
  is not about a branch (a branch store would lose them on a checkout). `agent.message()` starts an item
  with `In <commit_label>, ` when the thread has one, so the label comes from the thread itself, not from
  the scope that sends it. `init.reanchor()` reads the lines from `git show <head>:<path>` in this scope
  instead of the working tree, so comments never move or go outdated as the working tree changes (the
  commit never does, so they stay at their saved line).
- Viewed marks use the store key `commit:<key>` (`local_info.viewed_key`; the other scopes use the scope
  name), read in `load_local` and written in `files.set_checked`. Fingerprints never change here, so
  no mark is ever unticked.
- No auto-refresh: `set_scope` stops the `GHReviewAutoRefresh` group when entering the scope (a
  working-tree scope may have started it), and `autorefresh` checks `state.is_working_tree()` where it
  requests and runs. `R` re-resolves the argument; `reload_local` reopens the open diff when the base or
  the head moved (a range `A..HEAD` grows with `HEAD` while its base stays).
- While a comment buffer is open in a commit review, `R` refuses to move to another commit (the ref now
  names one) rather than redraw the panes under a comment written on the old one.
- `set_scope("commit")` resolves the ref before tearing anything down, so a bad ref leaves the open review
  untouched, and opens the commit list when given no ref. The list (`commits.open_list`, a `botright`
  scratch split with its own keymap surface `commits` and `ACTIONS`) shows `git log -n commits.limit` of
  HEAD, one commit per line (the help hint is in the winbar, so line N is entry N), and calls `set_scope`
  only from a choice, so `q` changes nothing. `<CR>` passes the commit's full sha; visual `<CR>` builds
  `<base>..<newest>` (`commits.selection_arg`), the base taken from `resolve_commit(<oldest>)` so a root
  commit gives the empty tree, which `resolve_commit` accepts as the left side of `..`. A picked range is
  therefore an ordinary typed range: same key, title, comments, and fixed full shas on `R`; a one-line
  selection passes the bare sha, so it is the single-commit review. `plugin/gh_review.lua` completes `commit` and, after it, recent short
  shas.

Every function that would reach GitHub branches on `state.is_local_mode()` at its top: thread
create/reply/resolve, the viewed toggle, start/submit/discard review, refresh. Content fetches run
`git show` in the repo root and never fall back to the GraphQL blob query.

### Agent send (`agent.lua`)

`agent.message()` builds reviewr.nvim's "Code review comments from my editor:" format. `agent.send()`
tries herdr (`herdr agent list`, then `herdr pane send-text` with a bracketed paste and
`herdr agent focus`), then `reviewr.transport.send()` if installed, then the clipboard. External
commands go through `agent.run()` so tests can stub them.

### Last-turn baseline (`turn.lua`)

Mirrors herdr-reviewr. A timer polls `herdr agent list` every second, folds the statuses of agents
whose `cwd` resolves to this worktree, plus agents in the herdr panes listed in
`$GH_REVIEW_TURN_PANES` whatever their `cwd` (any `working` → working; all `idle`/`done` → resting; else
hold), and on the resting → working edge commits a snapshot to `refs/worktree/gh-review/turn-base`.
The working → resting edge refreshes an open turn review. herdr subscribes status events per pane, so
following agents as they come and go would need resubscribing; polling keeps this simple. Without
herdr, `turn.baseline()` takes the newest (by ref file mtime) of that ref, herdr-reviewr's, and
reviewr.nvim's, or a `:GHReviewTurn` mark.

## Stack view

`files.lua` has two modes, `files` and `stack`. Both render a title line plus the body's own two
header lines, and keep an explicit `line -> item` map (the old `lnum - 3` file index is gone).

### Language adapters (`stack/lang/*.lua`)

Each adapter is chosen by extension and provides:

- `analyze(source, path)` -> `{ defs, calls, frames, imports }`. Defs merge clauses with the same
  module/name/arity and keep each clause range; `min_arity`/`max_arity` cover default arguments. Calls
  are `remote`, `local` (resolved against the enclosing module or its imports), `capture`, or
  `dynamic` (adjacent `Module, :atom, [list]` arguments or tuple elements). Each call carries `from`,
  the enclosing def's key or a pseudo frame (`test "…"`, module body).
- `reaches(call, def, analysis)`, `search_terms(def)`, `is_test(path)`, `entry_label(def)`,
  `data_keys(line)`.

Dispatch: `var.fun(args)` and `expr.fun(args)` (with parentheses; `opts.field` is map access) are calls of
kind `dispatch`. They reach public functions of modules that declare `@behaviour B`, or `use B` where `B`
declares `@callback` (found once per build: `rg -l @callback`, then those files parsed; a plain
`use Core.Logger` is not a behaviour), or modules the calling file names as values. Candidate caller files
for a callback are those containing its name and either its module's or a behaviour's last segment.

Elixir specifics: guarded heads (`when`), `, do:` bodies, nested modules named under their parent and
auto-aliased, `alias A.{B, C}`, `as:`, partial aliases (`BigPlay.NFL.f` after `alias X.BigPlay`),
`__MODULE__` chains, pipes (+1 arity), captures (`&f/1`, `&M.f/2`). Comment nodes are skipped
everywhere, since tree-sitter keeps them as named children inside pipelines and argument lists.

### Generator (`stack/build.lua`)

1. Changed functions: each changed file is parsed at base (`git show`) and head. A def is `new` when
   base has no def with that module/name and an overlapping arity range, `changed` when its own text
   (all clauses) differs, `deleted` when only base has it. Comparing text, not hunk ranges, matters:
   diff hunks often spill onto a neighbour's `end` line when code is inserted next to it.
2. Callers, one level at a time: two `rg` runs per level (all names, then all module segments over the
   matching files) give each frame's candidate files; those are parsed (cached by path, mtime, size)
   and calls matched with `reaches`. The climb stops after `max_context_hops` consecutive unchanged
   frames, at `max_depth`, or at `max_frames`. Test files are skipped unless `stack.tests`.
3. Roots are frames with no callers. Each root's single-callee chain is followed to the first changed
   or branching frame; roots that converge on the same frame form one group.
4. The feature: groups taken greedily by the amount of changed code they reach; a group joins unless
   half of its changed frames are already covered. Other groups are entry points into that code.
   `shared` marks the frame where such a group first enters the feature.
5. Sections (`rows.lua`): the feature's groups first; changed functions with no callers found; other
   entry points, summed up per crossing frame with each entry's own path below it; compile-time module
   bodies (a body that only captures functions, like Absinthe's `resolve &R.f/2`, is runtime wiring and
   stays with the entries); code reached only from tests.
6. Data edges: string keys written in added lines of one changed function and read in added lines of
   another, in another file, and containing `_`.

Measured on a large Elixir repository (2,789 `.ex` files): 108 changed functions, 146 frames, 125 files
parsed, 19 `rg` runs, about 3s cold.

### Folding

Stack mode uses `foldmethod=expr` with `files.foldexpr()`, which looks up a per-line level computed at
render time from each row's depth (`files.fold_levels`): a row whose next row is deeper starts a fold
(`>N`), others sit at their depth, and section titles and header lines are 0. The table is set before the
lines are written, since that is when Neovim recomputes expression folds. Expression folds keep their
open/closed state across redraws (build progress, `R`), which manual folds rebuilt on each render did not.
Measured on a 2,200-row view: about 4 ms to compute.

### View (`stack/view.lua`)

The build runs in a coroutine resumed with `vim.schedule`; the adapter yields after each file, and the
list redraws every 25 files. The result is cached per scope, base and file list, and invalidated on
scope switches and refreshes. `rows.lua` draws each subtree once and references it elsewhere. Notes in
the diff use their own namespace, cleared when the diff closes.

Row layout: frame and entry rows start with a two-column mark slot (the edge mark `⇢`/`⇉` if any, else
the status mark, else blank; only the edge mark has its own highlight), then the tree guides from
`rows.guides(rows)`, then the label. Guides are three columns per level (`│  ` or `   ` for each
ancestor level, by whether that ancestor has later siblings; `├─ ` or `└─ ` on the row's own level, by
whether it does), computed in one backward pass (later siblings) and one forward pass; section, file
and hunk rows end every tree. So a label's column depends only on its depth: before this, the mark sat
in the indentation and an unmarked row lined up with the marked children of the sibling above it. The
guides take `GHReviewStackGuide` (links to `NonText`). Folding reads `row.depth`, and `<CR>`, `gS` and
`target` use line numbers, so none of them read columns. `view.render({ result, rows })` draws given
rows instead of the review's build, for tests.

Compact rows: `view.display()` holds `{ compact, params }` for the session, starting from
`stack.compact` / `stack.params`; the files list's `a` and `C` (`toggle_params`, `toggle_compact`) flip
one and re-render. Neither changes the number of rows, so render's cursor clamp keeps the cursor on its
row. With `compact`, `rows.short_modules(rows.modules(rows))` maps every module on a row to its shortest
dotted suffix that no other module there ends with (grown a segment at a time), and a frame row whose
`path` equals the frame row directly above it shows `:line` only; any other row kind in between resets
that. `rows.frame_label(node, { module, params })` draws the label (`params = false`: `/#params`, each
parameter once, defaults and destructured ones included; nodes without known parameters keep the
`min..max` arity). Each frame and entry item carries `full` (unshortened label, repo path, line); while
anything is hidden `files.update_winbar()` (after each render and on `CursorMoved` in the files buffer)
puts it in the files window's winbar, `" "` on other rows so the list does not jump, and clears the
winbar otherwise. `rows.to_text` (debugging) keeps the full labels.

## PR drafts (`pr_drafts.lua`)

With `pr_drafts` (default), PR comments go to the same `local_store` local scopes use, at a path keyed by
host/owner/repo/number under `stdpath("data")`. New threads are stored in the GitHub thread shape
(`local_thread_N`); replies to GitHub threads are stored separately with the thread's first comment id
and appended to that thread as pending comment nodes by `pr_drafts.merged()`. Every place threads are
loaded from GitHub (`open`, `refresh_threads`) goes through `pr_drafts.attach`, which keeps the GitHub
nodes and re-merges drafts after each draft change, so signs, the thread buffer, navigation, and send-to-
agent see drafts like any pending comment.

`pr_drafts.publish(event, body)` runs sequentially: reuse the pending review or start one, add each draft
thread (`addPullRequestReviewThread`, extra comments as replies), add each draft reply
(`addPullRequestReviewComment`, `inReplyTo` = first comment id), then `submitPullRequestReview` unless
`event` is nil. Each draft is removed from the store once GitHub has it, so a failure part way leaves the
rest as drafts and the pending review open for a retry.

## Unified view (`unified.lua`)

`diff.show_diff` branches on `diff.view_mode()` (session toggle, default `config.diff_view`). In
unified mode the base buffer is still created and filled but never shown, so `state.left_bufnr`, base
comments, and the comment buffer's code context work unchanged. The head window is left out of diff
mode; `unified.render` draws on the head buffer in its own namespace:

- `vim.diff` hunks between the base lines and the head buffer's lines.
- Added lines: `line_hl_group = DiffAdd`. Paired changed lines are diffed character by character
  (lines up to 400 bytes) and the changed bytes get `GHReviewWordAdd` (on removed lines,
  `GHReviewWordDelete`). Side by side, `diff.apply_pane_hl` maps `DiffChange`/`DiffText`/`DiffTextAdd`
  per pane through window-local 'winhighlight'; `diff.restore_pane_hl` puts each window's own value back
  before the head pane's buffer can change (Vim saves window options per buffer), and a `BufWinEnter`
  guard strips the mapping from a buffer that left the head pane by a jump.
- Removed lines: `virt_lines` above the head line the block hangs above (`unified.anchor`), or below
  the last line for a removal at the end. Tabs are expanded, since virtual text shows them raw.
- Folds: manual folds over unchanged stretches, three lines of context per hunk, closed per
  `fold.level`.

`thread_position` maps base-side threads onto the head via `unified.base_to_head`, so signs, `gt`,
`K`, and `]t`/`[t` find them; `gc` offers the removed block above the cursor line (`removed_above`).
`]c`/`[c` run Vim's own diff jumps in a split view and hunk jumps in a unified one. `close_diff` and
the next `show_diff` clear the drawing, delete the manual folds, and wipe the unshown base buffer.

## Testing

Tests run in headless Neovim (`nvim --clean --headless`) and use a custom `run_test()` harness that wraps each test function in `pcall()` to capture errors. Test files:

| File                  | Coverage                                              |
|-----------------------|-------------------------------------------------------|
| `test_state.lua`      | State setters/getters, set_pr, threads, reset, get_participants |
| `test_config.lua`     | Config defaults, merging, validation, keymap helpers, fold modes |
| `test_diff_logic.lua` | Extmark placement, sign types, mtime tracking         |
| `test_ui.lua`         | Files list rendering, toggle, close, keymaps          |
| `test_thread.lua`     | Thread buffer rendering, metadata, close, omnifunc    |
| `test_navigation.lua` | Extmark placement across sides, refresh, edge cases   |
| `test_graphql.lua`    | GraphQL constant structure validation                 |
| `test_open.lua`       | URL/number parsing                                    |
| `test_scopes.lua`     | Local scopes against a temp repo: file lists, real-file diff, comments, store, viewed, scope switching, send |
| `test_commits.lua`    | Commit scope against a temp history: sha, short sha, `HEAD~1`, root, merge, rename and delete, ranges, bad refs, scratch head pane (split and unified), comments and their isolation, agent text, viewed per commit, no auto-refresh, `R`, the commit list (order, `<CR>`, visual ranges incl. a root end, `q`, its keymap surface), `c` key, completion |
| `test_agent.lua`      | Message format, herdr candidates and paste, reviewr and clipboard fallbacks |
| `test_turn.lua`       | Status folding, turn edges, snapshots, watcher, baseline ref precedence |
| `test_autorefresh.lua` | Focus, window-entry and save reloads, debounce, unchanged skip, `gR`, options |
| `test_files_position.lua` | Layout defaults, `files_position = "auto"` left/bottom by width, threshold, decided once per review, fixed positions, `P` after auto, validation |
| `test_comments.lua`   | `:GHReviewComments`: no review, entries across files sorted, tags (draft, agent, resolved, outdated, base, sent / not sent, draft reply), reply counts, `<CR>` routes to `diff.open`, replace in place, other lists untouched, current entry kept, emptied on close, refresh on save / refresh / reload / scope switch, `:cc` / `:cnext` / `:cprev` into the base and head panes (real file and commit scratch pane, from the list window, unified view), `<CR>` on another list |
| `test_review_api.lua` | `is_open`, `toggle` / `:GHReviewToggle` from the diff pane (view, files, stack, tree, position), unknown names, `jump_thread`, the no-review messages |
| `test_reload_guard.lua` | Reloads recorded (checktime, `:e!`), undo past a reload then write (prompt, cancel keeps the file, confirm writes and resets), a new branch after undoing past it, undo/redo after it, no reload, typed `:w`, `<cmd>w<cr>`, `:wa`, the switch and its validation, unmarked buffers, head buffers marked in both views and after close |
| `test_viewed.lua`     | Local viewed fingerprints: stored blobs, unticking with `[~]` on change (added, deleted, renamed), unrelated changes, re-tick, revert, legacy `true`, moved base, autorefresh, folder rows, commit scope |
| `test_stack_build.lua` | Generator on a Lua fixture repo: statuses, callers, dynamic edges, recursion, grouping, shared, limits, cache |
| `test_stack_elixir.lua` | Elixir adapter (skipped without the parser): heads, arities, aliases, imports, captures, pipes, triples, test frames, data keys |
| `test_pr_drafts.lua`  | Drafts with GraphQL stubbed: nothing sent on `:w`, reply drafts, reload, publish order and arguments, partial failure, upload-only, discard, `pr_drafts = false` |
| `test_unified.lua`    | Hunk mapping, folds, real-file head, highlights and removed lines, `]c`, base-side comments, `gu` both ways, cleanup |
| `test_help.lua`       | `?` float: configured keys per surface, disabled keys omitted, command descriptions, close/toggle |
| `test_stack_compact.lua` | Compact stack rows: suffix uniqueness and a collision, file elision after headers and on `↪` rows, arity with a default and a destructured parameter, non-dotted labels, config defaults and validation, the winbar full name, `a` / `C` keeping the cursor row, the choice kept across modes, the help |
| `test_stack_view.lua` | Stack mode in the files list: build, folds, `<CR>`, see-above jumps, diff notes, `]s`, `P`, no-checkout message |

Headless Neovim constraints:
- `startinsert` crashes in headless mode; tests pass body content directly to `open_new()` instead.
- `vim.o.hidden = true` is needed so tests can switch away from modified buffers without triggering E37.
- `bufhidden=hide` is needed to keep buffer content alive when switching windows.
