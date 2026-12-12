# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What This Is

Personal dotfiles for macOS (Apple Silicon), managed via symlinks from this repo to `$HOME`. Not a software project — there are no builds, tests, or linters. Changes are validated by sourcing configs or restarting the relevant tool.

The same repo runs on two Macs, a personal one and a work one, with different usernames and monitor setups (see AeroSpace). Don't assume anything that only holds on one of them.

Since the dotfiles in `$HOME` are symlinks into this repo, any installer that edits them is editing the repo (Docker Desktop appends to `.zprofile`). Check those diffs before committing and replace hardcoded `/Users/<name>` paths with `$HOME`.

## Setup & Installation

```bash
./install.sh    # Idempotent — safe to re-run. Installs Homebrew packages, symlinks dotfiles, sets up runtimes.
```

The install script symlinks individual files to `$HOME` and config directories to `~/.config/`. Existing files are backed up with timestamps before overwriting.

Pulling doesn't apply what `install.sh` installs (Homebrew packages, fonts, cloned repos). After pulling changes to `install.sh` from the other Mac, re-run it.

Git hooks live in `.githooks/` (`install.sh` sets `core.hooksPath`). After a pull, `after-pull` reloads AeroSpace if its config changed; add other tools that only read their config at startup there. It runs from both `post-merge` and `post-rewrite`, since `pull.rebase` makes most pulls a rebase.

## Workflow Requirements

- Update CLAUDE.md when a change adds a non-obvious constraint, gotcha or cross-machine assumption, or makes existing text here wrong. Don't document keymaps or features that are visible in the code.

## Validating Changes

- **Zsh config**: `zsh -i -c 'exit'` (check for errors/unexpected output), or `source ~/.zshrc` in a running shell
- **Tmux config**: `tmux source-file ~/.tmux.conf` or `prefix + r` (bound to reload)
- **Neovim**: `nvim/tests/run` runs headless checks of the real config (startup errors, servers attaching, past regressions) in a scratch directory; `nvim/tests/run <word>` runs only checks whose name contains it. When fixing a regression, add a check to `nvim/tests/check.lua`. Also `:checkhealth`, or `nvim --headless "+q"` for startup errors. Without file arguments nvim restores and re-saves the current directory's session, so run session/layout tests from a scratch directory with `XDG_STATE_HOME` pointed at a temp dir
- **`ws`** (`bin/ws`): `tests/ws` runs it against scratch repos and its own tmux server; it never touches the real tmux server or repos. Add a check there when changing `ws`, especially `ws done`'s refusals.
- **Shell startup time**: `ZSH_PROFILE=1 zsh -i -c 'zsh-profile'` (built-in profiling support)

## Architecture

### Shell Stack (Zsh)

`.zshrc` is the entry point. Load order matters:

1. `compinit` (completion system, cached for 24h)
2. **Antidote** plugin manager loads `.zsh_plugins.txt` -> generates static `.zsh_plugins.zsh`
3. OMZ lib (subset) + git plugin, zsh-autosuggestions, zsh-syntax-highlighting
4. **Starship** prompt (`config/starship.toml`, Catppuccin Mocha palette)
5. Sourced files: `.aliases`, `.functions.zsh`, `.extra` (gitignored, for secrets/local overrides)
6. **FZF** key bindings and completion
7. **Mise** (replaces nvm/jEnv — universal runtime manager)
8. **Atuin** (replaces built-in history search, Ctrl-R and up-arrow)

- `.zsh_plugins.zsh` is generated — edit `.zsh_plugins.txt`, then restart the shell.
- Optional runtime env files (e.g. `~/.deno/env`) must be guarded with an existence check; Homebrew installs don't create them.
- Git completion uses zsh's built-in `_git` (wrapped by `_git_with_file_fallback`). Don't source upstream `git-completion.zsh`: it needs `git-completion.bash` alongside it.

### Scripts (`bin/`)

On `PATH` via `.zshenv`. Any symlink committed here must be relative: the username differs between the two Macs.

`ws review` also runs from launchd (`setup_ws_review` in `install.sh`, only where `~/.config/ws/review.json` exists). launchd gives it no shell environment, so `bin/ws-review-daily` sources `~/.zshenv` for `PATH` and `~/.extra` for `GITHUB_TOKEN`; moving the token out of `~/.extra` breaks the scheduled run. Edits to that script apply at the next run; changes to the schedule in `install.sh` need `install.sh` re-run to reload the job.

`devmux` (built from `../devmux` into `~/.local/bin/devmux` by `setup_devmux` in `install.sh`) also runs under launchd only where `~/.config/devmux/config.toml` exists. `bin/devmux-daemon` sources `~/.zshenv`, activates `mise` shims (so managed dev servers pick up per-worktree runtimes), and sources `~/.extra`. `.tmux.conf` notifies it on `client-session-changed[25]`, and `bin/ws` shows managed servers in its picker/preview and stops them on `ws done` / `ws prune`.

`ws` keeps one git worktree per branch under `~/github/.worktrees/<repo>/<branch>` (`WS_ROOT`), each with a tmux session named `<repo>/<branch>`; `<repo>` is the repo's path below `~/github` (e.g. `work/app`), so same-named repos stay apart. It stores nothing: `git worktree list` and the tmux sessions are the source of truth. `ws done` refuses whenever work could be lost (`--force` skips only the checks that commits are on a remote or merged), including unsaved buffers in any Neovim, which it finds by their RPC sockets under `$TMPDIR/nvim*`. The picker's Claude status comes from Claude Code hooks in ai-dotfiles' `claude/settings.json`, which run `bin/claude-tmux-status` to set the pane options `@claude` and `@claude_since`; without those hooks a running Claude shows as plain "claude".

[everything.fzf](https://github.com/junegunn/everything.fzf) scripts (`claude.fzf`, `pr.fzf`, …) aren't in `bin/`: `setup_everything_fzf` in `install.sh` clones the repo to `~/github/everything.fzf` and links every `*.fzf` into `~/.local/bin` (first on `PATH`). Re-run it to pick up new scripts.

### Neovim (`nvim/`)

Lua config using **lazy.nvim**. Entry point: `nvim/init.lua`; leader is comma.

- `lua/faruzzy/` — options, keymaps, autocommands
- `lua/plugins/` — one spec per file. Only top-level files are imported; a subfolder needs an `init.lua` or its specs are silently ignored.
- `lua/config/` — plugin logic kept out of specs (e.g. `config/fzf-lua/`, `config/lualine/`)
- `lua/lsp/` — server configs (`servers.lua`, `servers/*.lua`) and LSP helpers

Gotchas:
- **Lazy loading:** every spec needs a `keys`/`cmd`/`event`/`ft` trigger. Plugins that set up `FileType` autocmds (nvim-ts-autotag, endwise) must load on `BufReadPre`/`BufNewFile` or they miss the first buffer.
- **Closing fzf-lua pickers programmatically:** send fzf an Esc (`nvim_chan_send` to its terminal) rather than closing its window; closing kills fzf before fzf-lua saves the query, so `<C-g>` resumes empty.
- **Startup-time side effects:** lazy evaluates every spec file at startup, but a module only runs when required. Anything that must run at startup goes in a spec's `init` (e.g. fzf-lua's buffer→window tracker).
- **Colorscheme:** Catppuccin loads eagerly (`lazy = false`). Lazy-loading it races lualine's `auto` theme at VimEnter and leaves the statusline grey.
- **No nvim-lspconfig:** servers use native `vim.lsp.config`, so whatever lspconfig would inject must live in `lua/lsp/servers/*.lua`. Example: `eslint.lua` sets `settings.workspaceFolder` in `before_init`, or every diagnostic request fails.
- **`root_markers` are priority-ordered, not nearest-wins:** use nested groups and keep project markers ahead of the global `~/.eslintrc` fallback.
- **ESLint:** its pull diagnostics aren't in `vim.lsp.diagnostic.get_namespace(client.id, true)`; match on diagnostic `source` instead. Its first request in a fresh buffer can exceed `request_sync`'s 1s default, so pass a longer timeout.
- **ruby-lsp** is a gem, so Mason installs it with whatever `ruby` is on PATH, and the gem pins that Ruby in its shebang. Mise provides Ruby 4 only under `~/github` (`~/github/mise.toml`); elsewhere it's macOS's 2.6, which ruby-lsp doesn't support. Install it from nvim started inside `~/github`, and after a Ruby upgrade run `:MasonInstall --force ruby-lsp`.
- **tsgo** is set up by tsgo.nvim (from GitHub, pinned in `lazy-lock.json`), not here. A temporary `dir = '~/github/tsgo.nvim'` loads a local checkout, but lazy leaves local plugins out of the lockfile, so its entry disappears until the `dir` is removed.
- **Git revision buffers** (`fugitive://`, `diffview://`): the shared `LspAttach` in `plugins/lsp.lua` detaches servers there, since they can't resolve relative imports.
- **Stale diagnostics after a restart:** Neovim only clears a stopped client's diagnostics on buffers it was attached to, but servers also publish for others (tsgo reports `tsconfig.json` errors). `plugins/lsp.lua` resets every namespace of a client once it stops.
- **Sessions** (persistence.nvim) are per directory and git branch. Auto-restore loads only that exact branch's session (`load()` falls back to main's) and runs via `vim.schedule` after VimEnter; sourced inside VimEnter, the first restored buffer never gets its FileType. Neo-tree windows are closed before saving and reopened after loading, tracked in the `NeoTreeSession` global (`sessionoptions` has `globals`); reopen with `Neotree focus`, since `Neotree show` jumps back to the previous window, which after a tab switch is in another tab.
- **Auto-save:** tsx/jsx are excluded from auto-save.nvim and saved by a separate 2s idle timer outside insert mode, so format-on-save never runs mid-edit.
- **Keymaps:** don't map a key that is also the prefix of other mappings (e.g. `<Leader>c` vs `<Leader>ca`); Neovim waits `timeoutlen` before firing it.
- **Treesitter query predicates:** `#match?` patterns are very magic (`\v`), so groups are `(a|b)` and word end is `>`; `\(a\|b\)` silently never matches. Language injections live in `nvim/after/queries/<lang>/injections.scm` with `;; extends`.
- **Floats** inherit borders from `opt.winborder`; don't pass `border =` per call.
- **Diagnostics:** unused/deprecated hints are dimmed via `DiagnosticUnnecessary` instead of virtual text, so `DiagnosticUnderlineHint` has no underline style.

### Tmux (`.tmux.conf`)

Prefix is `C-x` (not default `C-b`). Plugins via tpm: catppuccin/tmux, tmux-resurrect + tmux-continuum, vim-tmux-navigator.

Resurrect restores Claude panes through `bin/claude-resume`, which resumes the conversation recorded in the save file's `claude` lines. Those come from the `@claude_session` pane option, which the Claude hooks set via `claude-tmux-status`; without the hooks a restored pane opens `cr .` instead. Resurrect `eval`s `@resurrect-processes`, so an entry containing `->` needs inner double quotes, or the `>` redirects to a file in whatever directory restore runs in.

Popup bindings that run shell functions use `zsh -c "source ~/.functions.zsh; <fn>"`, never `zsh -ci`: background jobs started by `.zshrc` (e.g. Atuin's indexer) make fzf inside `$(...)` fail with `input/output error`.

### Git (`.gitconfig`, `.functions.zsh`)

- Pager is git-delta (Catppuccin theme in `catppuccin.gitconfig`). Its default auto paging prints short output straight to the terminal; fzf loops that show diffs (e.g. `fstash`) must force `--paging=always` or the next fzf frame covers it.
- `git fzf` is a thin alias for `gfzf` in `.functions.zsh`; edit the browser there.
- Git subcommands longer than a one-liner go in `bin/git-<name>` (git runs it as `git <name>`), not as escaped shell inside a `.gitconfig` alias.
- Stash helpers: `stash^{/text}` only searches the newest stash, so name lookups go through `git stash list` (`sfind`). `git stash create` has no `--include-untracked`; `checkpoint` stages into a temporary index instead.
- fzf-git (`fzf-git.sh`) is sourced from the repo path by `.functions.zsh`, not symlinked into `$HOME`.
- Work identity: repos under `~/github/work/` include `~/.gitconfig-work` via `includeIf`. That file is machine-local, written by `install.sh` on the work Mac; if it's missing, git silently ignores the include.

### AeroSpace (`config/aerospace/aerospace.toml`)

One workspace per app (`alt-<key>` to switch, `alt-shift-<key>` to move a window). Shared by two setups:
- **Home**: three `DELL U2715H` monitors, laptop lid closed. Refer to them by position (1 = left, 2 = center, 3 = right): macOS numbers the identical Dells differently on each Mac. With the lid open the laptop sits under the center Dell, so it takes position 3 and the right Dell becomes 4: right-monitor workspaces use `[4, 3]`, and the left Dell is `'^DELL U2715H'` (a pattern resolves to its leftmost match).
- **Work**: built-in display + one Philips wide monitor (`PHL 346B1C`).

- Workspaces that must land sensibly in both setups use a list in `[workspace-to-monitor-force-assignment]` (first connected match wins), e.g. `[4, 3, 'built-in']` or `['^PHL 346B1C$', 1]`.
- `alt-<key>` bindings are global, so they shadow the same Option shortcut in every app (e.g. `alt-s` is unavailable to fzf).
- Window-specific behavior that `on-window-detected` can't express (titles set after creation, layouts depending on which apps are open) lives in `sync-*.sh` scripts run on startup and focus change.
- Validate with `aerospace reload-config`. Inside `run` strings, avoid backslashes and quote monitor names containing spaces (e.g. `"move-node-to-monitor 'DELL U2715H [(]3[)]'"`), or the whole config fails to load.

## Key Conventions

- **Theme**: Catppuccin Mocha everywhere (terminal, neovim, tmux, git-delta, bat, starship)
- **Fonts**: Nerd Fonts (FiraCode, JetBrains Mono). Ghostty uses Apple's plain Monaco and draws Nerd Font icons from its built-in symbols font, sized like the normal variant. The patched Monaco Nerd Font Mono (`install_monaco_nerd_font` in `install.sh`) shrinks icons to one cell and lacks the Unicode spaces (U+2000-U+200A) that fzf-lua uses as icon separators; it only has real bold/italic faces where plain Monaco gets synthesized ones
- **Commit style**: Conventional commits (`feat:`, `fix:`, `perf:`, `chore:`, `refactor:`). Never include `Co-Authored-By` trailers. Aim for concise: the subject alone when the change speaks for itself, a body when the why isn't obvious from the diff, and only as much detail as that context needs. Write it the way a person would explain the change, not as a generated summary.
- **Commit grouping**: Group related commits where it makes sense
- **Branch naming**: `feature/description`, `master` is the main branch
- **Philosophy**: Vim keybindings everywhere (shell, tmux, editor, IDE)
