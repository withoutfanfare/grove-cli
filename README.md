# grove - Git Worktree Manager

**grove keeps every branch in its own folder, so you can work on several at once without stashing, switching, or losing your place.** It is a command-line tool for managing [git worktrees](#what-are-git-worktrees) with optional [Laravel Herd](https://herd.laravel.com) integration.

**Framework-agnostic by design.** The core `grove` tool handles git worktree operations only. Framework setup (Laravel, Node.js, etc.) happens in lifecycle hooks that you can use, tweak, or ignore.

> This README is the front door: install grove, create your first worktree, and find any command fast. It is written for someone who has never used grove. Deeper reference material lives under [`docs/`](#further-reading).

## Contents

- [At a glance](#at-a-glance)
- [Requirements](#requirements)
- [Installation](#installation)
- [What are Git Worktrees?](#what-are-git-worktrees) — read this first if worktrees are new to you
- [First-time onboarding](#first-time-onboarding)
- [Quick Reference](#quick-reference)
- [Common Workday Scenarios](#common-workday-scenarios)
- [Configuration](#configuration)
- [Flags](#flags)
- [Troubleshooting](#troubleshooting)
- [Further Reading](#further-reading)
- [Tips](#tips)
- [Contributing & Testing](#contributing--testing)

## At a glance

- Keep multiple branches open at the same time, each in its own folder
- Create and clean worktrees with one command
- Optional Laravel Herd URLs, database setup, and artisan shortcuts
- Safe by default: health checks, branch protection, mismatch warnings, and `grove lock` for worktrees that must never be removed
- Batch commands for pulling, building, and syncing across worktrees
- Optional service management for Horizon, Reverb, and schedulers

## Requirements

- **macOS only.** The installer hard-stops on Linux or Windows. Linux and Windows (via WSL) support is planned — see the [roadmap](docs/development/roadmap.md).
- **Required:** `zsh` and `git` (the installer will not proceed without them).
- **Optional, for fuller functionality:**
  - `fzf` — interactive pickers (`grove add -i`, branch selection)
  - `jq` — pretty-printed JSON (`--pretty`)
  - `mysql` — per-worktree databases (used by the example database hooks)
  - [Laravel Herd](https://herd.laravel.com) — automatic HTTPS `.test` site URLs

The installer checks for all of these and tells you what is missing.

## Installation

```bash
# 1) Clone the repo
git clone git@github.com:withoutfanfare/grove-cli.git ~/Projects/grove-cli

# 2) Run the installer
cd ~/Projects/grove-cli
./install.sh

# 3) Open a new terminal, then sanity-check
grove --version
grove doctor
```

The installer symlinks `grove` into `/usr/local/bin` (override with `GROVE_INSTALL_DIR`), installs zsh tab-completion, and creates `~/.groverc` plus the `~/.grove/` directories. It also copies the bundled example Laravel hooks; re-running over existing hooks prompts you, or you can pass a hook mode up front:

```bash
./install.sh --merge       # keep existing hooks, add any new examples (default)
./install.sh --overwrite   # replace hooks with the examples (backs up the old ones first)
./install.sh --skip-hooks  # leave hooks untouched
./install.sh --help        # full list of flags and env vars
```

> **`command not found: grove` after install?** Your install directory is probably not on your `PATH`. The installer prints the exact line to add — by default:
> ```bash
> echo 'export PATH="/usr/local/bin:$PATH"' >> ~/.zshrc
> ```
> Then open a new terminal.

For detailed install options, manual install, or platform notes, see [docs/guides/getting-started.md](docs/guides/getting-started.md).

## First-time onboarding

> New to worktrees? Skim [What are Git Worktrees?](#what-are-git-worktrees) and [The Golden Rule](#the-golden-rule-one-branch-per-worktree) first — the steps below will make more sense.

A few terms used below:

- **Bare repo** — a copy of a repository with no working files of its own; it stores the git history that all your worktrees share. grove keeps one per project (e.g. `~/Herd/example-app.git/`).
- **Worktree** — a real, checked-out folder for a single branch. You edit, run, and commit here.
- **Herd** — [Laravel Herd](https://herd.laravel.com), which serves each worktree at its own HTTPS `.test` URL (optional).

1. **Run the setup wizard**
   ```bash
   grove setup
   ```
   This asks a few friendly questions and creates your `~/.groverc` config.

2. **Clone your project as a bare repo**

   ```bash
   grove clone git@github.com:your-org/example-app.git example-app staging
   ```

   - `example-app` is the short name you'll type in most commands
   - `staging` (or `main`) is the default branch to create a worktree for
   - This creates a bare repo at `~/Herd/example-app.git/` and a worktree for the branch

   **Manual option** (if you prefer):
   ```bash
   cd ~/Herd
   git clone --bare git@github.com:your-org/example-app.git example-app.git
   grove add example-app staging
   ```

   **Register an existing checkout or bare repository**

   ```bash
   grove register /path/to/example-app
   ```

   Select the repository root. Grove adds a link to its Git directory under `HERD_ROOT`, so the existing checkout stays in place. The same path can be registered again. A different repository using the same name is refused.

3. **Jump in**
   ```bash
   cd "$(grove switch example-app staging)"
   ```

   `grove switch` (and `grove cd`) print the worktree's path to stdout; wrapping the command in `cd "$(...)"` is what moves your shell into that folder. `grove switch` additionally opens the worktree in your editor and browser. (The [Quick navigation function](#quick-navigation-function) tip turns this into a short `gcd` command.)

4. **Daily flow**
   ```bash
   grove add example-app feature/my-branch
   cd "$(grove switch example-app feature/my-branch)"
   ```

**Golden rule:** one worktree = one branch. Do not run `git checkout` inside a worktree — switch worktrees instead. See [The Golden Rule](#the-golden-rule-one-branch-per-worktree) for why.

---

## What are Git Worktrees?

Normally, you have one working directory per repository. If you're working on a feature and need to fix a bug on another branch, you have to stash your changes, switch branches, fix the bug, switch back, and unstash.

**With worktrees**, you can have multiple branches checked out at the same time, each in its own directory:

```text
~/Herd/
├── example-app.git/                    # Bare repo (stores all git data)
└── example-app-worktrees/              # Worktrees organised by repo
    ├── example-app-staging-a7a1a7f0a225/
    ├── example-app-feature-login-4912dd0d3e6b/
    └── example-app-bugfix-123-ecfe2fe56af9/
```

Each worktree is a fully functional working directory with its own `.env`, `vendor/`, `node_modules/`, etc. You can have them all running simultaneously with different URLs in Laravel Herd.

### The Golden Rule: One Branch Per Worktree

**Each worktree is the permanent home for ONE specific branch.** The directory name tells you which branch belongs there.

| Do | Don't |
|----|-------|
| `grove switch example-app feature/login` | `git checkout feature/login` inside a worktree |
| `grove add example-app feature/new-thing` | `git switch main` inside a worktree |
| `git commit`, `git push`, `git pull` | `git checkout` or `git switch` to a different branch |
| `git rebase`, `git merge`, `git stash` | Switch branches in SourceTree/VS Code Git panel |

Think of each worktree as a **dedicated workspace** for one branch:

| Directory | Branch | Purpose |
|-----------|--------|---------|
| `example-app-worktrees/example-app-staging-a7a1a7f0a225` | `staging` | Integration testing, merges |
| `example-app-worktrees/example-app-feature-login-4912dd0d3e6b` | `feature/login` | Login feature development |
| `example-app-worktrees/example-app-bugfix-cart-7d12c3103afd` | `bugfix/cart` | Cart bug fix |

You don't "switch branches" -- you **switch worktrees**.

If you accidentally ran `git checkout` inside a worktree, `grove status` will warn you. Fix it:
```bash
cd ~/Herd/example-app-worktrees/example-app-feature-login-4912dd0d3e6b
git checkout feature/login              # Put the right branch back
```

---

## Quick Reference

All grove commands at a glance. For detailed usage, flags, and JSON schemas, see [docs/reference/commands.md](docs/reference/commands.md).

```bash
# Example repo name used throughout: `example-app`

# Setup + sanity checks
grove clone git@github.com:your-org/example-app.git example-app
grove setup
grove doctor
grove config
grove repos
grove version                                         # print the version (also: grove --version)

# Create / rename / remove worktrees
grove add example-app staging
grove add example-app feature/login
grove add example-app feature/api origin/staging
grove add -i                                          # interactive wizard (also: grove -i; needs fzf)
grove add example-app feature/api --template=backend  # use template (also: -t backend)
grove add example-app feature/very-long-branch-name --dir short  # short folder/URL/DB name (alias: --as)
grove add example-app feature/api --dry-run           # preview without creating
grove move example-app feature/login login
grove rm example-app feature/login
grove rm --dry-run example-app feature/login          # preview without removing
grove rm --drop-db --delete-branch example-app feature/login
grove rm --allow-protected example-app staging        # remove a protected branch's worktree
grove rm --path=/path/to/detached-worktree example-app  # remove a detached worktree by its folder
grove lock example-app feature/login "Still working on it"  # rm refuses it, even with -f
grove unlock example-app feature/login

# Navigate
# cd / code / open auto-detect the repo + branch when run from inside a worktree.
# switch and exec do NOT auto-detect (see the inline notes below).
cd "$(grove cd example-app feature/login)"
grove code example-app feature/login    # open in editor (auto-detects from inside a worktree)
grove open example-app feature/login    # open URL in browser (auto-detects from inside a worktree)
grove switch example-app feature/login  # cd + code + open in one (repo required, no auto-detect)
grove exec example-app feature/login php artisan migrate  # (repo + branch required)

# Git ops + visibility
grove ls example-app
grove status example-app
grove dashboard
grove info example-app feature/login
grove fetch example-app                               # refresh remote refs only (no checkout)
grove pull example-app feature/login
grove pull-all example-app
grove sync example-app feature/login
grove diff example-app feature/login
grove summary example-app feature/login
grove log example-app feature/login -n 10
grove changes example-app feature/login
grove branches example-app
grove prune example-app
grove prune-plan example-app                          # JSON preview of exact merged branch targets
grove prune-execute example-app plan.json             # remove only the targets in a confirmed plan
grove removal-check example-app feature/login         # read-only removal verdict (JSON)
grove recent 10
grove health example-app
grove report example-app                              # markdown status report
grove report example-app --output report.md          # write report to a file

# Parallel commands
grove build-all example-app
grove exec-all example-app npm test

# Laravel shortcuts
grove migrate example-app feature/login
grove tinker example-app feature/login
grove fresh example-app feature/login

# Services (optional -- for Horizon/Reverb/scheduler management)
grove services                          # show help or status
grove services add myapp                # register an app
grove services status                   # check all services
grove services start myapp              # start services
grove services stop myapp               # stop services
grove services restart all              # restart everything
grove services switch myapp feat-x      # point -current at another worktree
grove services apps                     # list registered apps
grove services horizon myapp            # open Horizon dashboard
grove services logs myapp               # tail Horizon logs
grove services doctor                   # check dependencies

# Shortcuts
grove @1                                # most recent worktree
grove code example-app feat-auth        # fuzzy match: feature/auth-improvements

# Utilities
grove clean example-app
grove alias add login example-app/feature/login
grove switch login                          # use the alias in place of a repo
grove group add client-work example-app another-app
grove build-all @client-work                # run across every repo in the group
grove exec-all @client-work npm test        # exec across the group
grove templates
grove repair example-app
grove restructure example-app               # migrate worktrees to the nested layout shown above
grove cleanup-herd
grove unlock example-app                    # no branch: clear stale git lock files
grove share-deps status
grove upgrade
```

---

## Common Workday Scenarios

### Starting your day

```bash
# Check what you were working on
grove status example-app

# Pull all worktrees to get overnight changes
grove pull-all example-app

# Pick a worktree to jump into (opens an fzf picker; requires fzf)
cd "$(grove switch example-app)"
```

### Starting a new feature

```bash
# Create worktree (auto-creates branch from staging, runs post-add hooks)
grove add example-app feature/user-avatars

# Opens editor + browser, prints path for cd
cd "$(grove switch example-app feature/user-avatars)"
```

### Reviewing a colleague's PR

```bash
# Create worktree for their branch
grove add example-app feature/colleague-work

# Open it up
cd "$(grove switch example-app feature/colleague-work)"

# Refresh dependencies and assets, preserving the database
grove fresh example-app feature/colleague-work

# When done reviewing, clean up
grove rm --drop-db example-app feature/colleague-work
```

### Quick hotfix on staging

```bash
# Make sure staging is up to date
grove pull example-app staging

# Open staging
cd "$(grove switch example-app staging)"

# Make your fix, commit, then switch back
cd "$(grove switch example-app feature/current-work)"
```

### Keeping your feature branch up to date

```bash
# Sync your branch with latest staging (fetches + rebases)
grove sync example-app feature/user-avatars

# If there are conflicts, resolve them then:
git rebase --continue

# After syncing, you may need to force push
git push --force-with-lease
```

### Switching between features

```bash
# Quick switch with fzf picker
cd "$(grove switch example-app)"

# Or explicit branch
cd "$(grove switch example-app feature/other-feature)"
```

### End of day cleanup

```bash
# See what branches you have
grove ls example-app

# Remove branches you're done with (keeps backup)
grove rm example-app feature/completed-work

# Or drop the database too
grove rm --drop-db example-app feature/completed-work

# Clean up merged branches
grove prune -f example-app
```

### After a PR is merged

```bash
# Remove the worktree and delete the local branch
grove rm --delete-branch --drop-db example-app feature/merged-feature

# Update staging
grove pull example-app staging

# Sync other feature branches with new staging
grove sync example-app feature/other-feature
```

---

## Configuration

Create `~/.groverc` (or run `grove setup`). This mirrors what the installer writes:

```bash
HERD_ROOT=$HOME/Herd                    # Where bare repos and worktrees live
DEFAULT_BASE=origin/staging             # Base branch for new worktrees
DEFAULT_EDITOR=cursor                   # Editor command (cursor, code, zed, phpstorm)
DB_HOST=127.0.0.1                       # MySQL host
DB_USER=root                            # MySQL user
DB_PASSWORD=                            # MySQL password
DB_CREATE=true                          # Let the example hooks create a per-worktree database
DB_BACKUP=true                          # Back up the database when removing a worktree
DB_BACKUP_DIR="$HOME/.grove/backups"    # Where database backups go
PROTECTED_BRANCHES="staging main master"
```

**Per-repo overrides:** drop a `.groveconfig` file in a project's bare repo (`$HERD_ROOT/<repo>.git/`) to override `DEFAULT_BASE`, `GROVE_URL_SUBDOMAIN`, `PROTECTED_BRANCHES`, or `GROVE_STALE_THRESHOLD` for that repo only.

For full configuration options (including the `GROVE_*` environment-variable overrides, whose names differ from the config-file keys), see [docs/reference/configuration.md](docs/reference/configuration.md).

### Hooks

Hooks run custom scripts at various points in the worktree lifecycle. Create executable scripts in `~/.grove/hooks/`:

| Hook | When it runs | Can abort? |
|------|--------------|------------|
| `pre-add` | Before worktree creation | Yes |
| `post-add` | After worktree creation | No |
| `pre-rm` | Before worktree removal | Yes |
| `post-rm` | After worktree removal | No |
| `post-pull` | After `grove pull` succeeds | No |
| `post-sync` | After `grove sync` succeeds | No |
| `post-switch` | After `grove switch` succeeds | No |
| `pre-move` | Before `grove move` | Yes |
| `post-move` | After `grove move` succeeds | No |

**Hook variables available:** `GROVE_REPO`, `GROVE_BRANCH`, `GROVE_BRANCH_SLUG`, `GROVE_PATH`, `GROVE_URL`, `GROVE_DB_NAME`, `GROVE_HOOK_NAME`

**Multiple hooks:** Create a `.d` directory (e.g., `~/.grove/hooks/post-add.d/`) with numbered scripts. Repo-specific hooks go in subdirectories matching the repo name; they run interleaved with the global scripts in one sequence ordered by filename, so a repo hook numbered `02-` runs between global `01-` and `03-` hooks.

The installer includes example Laravel hooks. Run `grove doctor` to verify hooks are set up correctly.

### Service Management (Optional)

Grove includes optional service management for Laravel apps using Supervisor, Horizon, Reverb, or scheduled tasks. Entirely opt-in -- invisible if no apps are registered.

```bash
# Register an app
grove services add myapp

# Check everything is working
grove services doctor

# Daily use
grove services status               # show all service status
grove services start myapp          # start services
grove services stop myapp           # stop services
grove services restart all          # restart everything
grove services horizon myapp        # open Horizon dashboard
grove services logs myapp           # tail Horizon logs
grove services logs myapp reverb    # tail Reverb logs
```

When you run `grove switch`, the bundled `post-switch` hook restarts services for the switched app. This works out of the box on a default install that kept the example hooks; if you installed with `--skip-hooks` or removed that hook, nothing restarts.

For full setup, config format, and troubleshooting, see [docs/guides/services.md](docs/guides/services.md).

---

## Flags

| Flag | Description |
|------|-------------|
| `-q, --quiet` | Suppress informational output |
| `-f, --force` | Skip confirmations / force protected branch removal (does not bypass the removal gate) |
| `-i, --interactive` | Launch interactive worktree creation wizard |
| `--json` | Output in JSON format (machine-readable data contract, consumed by scripts and the grove-app desktop application) |
| `--pretty` | Pretty-print JSON output with colours (needs `jq`) |
| `--dry-run` | Preview actions without executing (`grove add`, `rm`, `clean`) |
| `--allow-protected` | Allow removing a protected branch's worktree, nothing else (with `rm`) |
| `--delete-branch` | Delete branch when removing worktree |
| `--keep-ignored` | With `removal-check` or `rm`, allow ignored files to be kept in a private compressed archive. Removal verifies the archive before deleting and reports its path in `ignored_archive`. |
| `--path=<path>` | Remove a detached worktree by its folder (with `rm`) |
| `--drop-db` | Drop database when removing worktree |
| `--no-backup` | Skip database backup when removing worktree |
| `--no-cache` | Bypass the fetch cache (always fetch fresh) |
| `--refresh` | Clear the fetch cache before running the command |
| `--template=<name>`, `-t <name>` | Apply template when creating worktree |
| `--all-repos` | Broaden `prune` / `pull-all` / `build-all` / `exec-all` to all repositories |
| `-v, --version` | Show version (add `--check` to check for updates) |

Some flags are specific to a single command but still accepted on the command line:

| Flag | Used by |
|------|---------|
| `--dir <name>`, `--as <name>` | `grove add` — custom folder name; the Herd URL and database follow it, the git branch stays the same |
| `--output <file>` | `grove report` — write the report to a file instead of stdout |
| `-n N` | `grove log` — limit the number of commits shown (default 5) |
| `--recovery` | `grove repair` — attempt more aggressive recovery |
| `--` | End-of-options marker — everything after it is passed through verbatim. `exec` / `exec-all` pass unknown flags such as `-la` to the command, but refuse a grove flag (`-f`, `-q`, `-v`, …) after the command unless it follows `--` |

See the [Command Reference](docs/reference/commands.md) for every flag and the full JSON schemas.

---

## Troubleshooting

### `command not found: grove`

Your install directory (default `/usr/local/bin`) is not on your `PATH`. Add it and open a new terminal:
```bash
echo 'export PATH="/usr/local/bin:$PATH"' >> ~/.zshrc
```

### "Bare repo not found"

Clone the repo first:
```bash
grove clone git@github.com:your-org/example-app.git example-app
```

### "Worktree already exists"

Either use the existing worktree (`grove cd example-app branch`) or remove it first (`grove rm example-app branch`).

### Branch not found

Fetch latest branches:
```bash
git --git-dir="$HOME/Herd/example-app.git" fetch --all
```

### Worktree has uncommitted changes

Commit or stash before removing/syncing:
```bash
cd "$(grove cd example-app feature/work)"
git stash
```

### Rebase conflicts during sync

1. Navigate to the worktree: `cd "$(grove cd example-app feature/branch)"`
2. Resolve conflicts in your editor
3. `git add <resolved-files>`
4. `git rebase --continue` (or `git rebase --abort` to cancel)

### Can't remove staging/main/master worktree

Protected branches need `--allow-protected`, which lifts only that check:
```bash
grove rm --allow-protected example-app staging
```
`-f` also works, but it overrides more: it forces git to remove the folder even with untracked files, removes a worktree the live site (`-current` link) points at, and, with `--drop-db`, goes ahead without any database backup or drop when grove cannot tell which database is the worktree's. Neither flag bypasses the removal gate or a lock.

### `WORKTREE_LOCKED`: the worktree is locked

Someone locked it (`grove lock`, `git worktree lock`, or a tool such as Supacode) so it would not be removed. `-f` does not override a lock. If you really mean to remove it:
```bash
grove unlock example-app feature/login
grove rm example-app feature/login
```

### Database not created

grove core never touches databases. Database creation is done by the bundled example hooks (see `examples/hooks/`), and only when `DB_CREATE=true` and those hooks are installed — see [Database per worktree](#database-per-worktree) for the full model. If a worktree's database is missing:

1. Check the example database hooks are installed and executable: `grove doctor`
2. Check MySQL is running: `mysql -u root -e "SELECT 1"`
3. Set password in `~/.groverc` if needed: `DB_PASSWORD=your_password`
4. To opt a worktree out entirely, set `DB_CREATE=false`

### fzf picker not working

Install fzf: `brew install fzf`

### SSH authentication issues

```bash
eval "$(ssh-agent -s)"
ssh-add ~/.ssh/id_ed25519
```

---

## Further Reading

| Document | What's in it |
|----------|-------------|
| [Command Reference](docs/reference/commands.md) | Every command, flag, and JSON schema in detail |
| [Configuration Reference](docs/reference/configuration.md) | All config options and environment variables |
| [Services Guide](docs/guides/services.md) | Full Horizon/Reverb/Supervisor service management setup |
| [Advanced Guide](docs/guides/advanced.md) | Templates, aliases, groups, multi-repo ops, developer guide |
| [Getting Started](docs/guides/getting-started.md) | Detailed installation and platform notes |
| [Tutorials](docs/guides/tutorials.md) | Step-by-step recipes and onboarding walkthroughs |
| [Release Verification](docs/release-packaging-verification.md) | Tauri app compatibility checklist |

---

## Tips

### Use aliases for common repos

Add to `~/.zshrc`:
```bash
alias gs="grove status example-app"
alias gl="grove ls example-app"
alias gc="grove code example-app"
```

### Quick navigation function

Add to `~/.zshrc`:
```bash
# Usage: gcd example-app feature/login
gcd() {
  cd "$(grove cd "$@")"
}
```

### Database per worktree

The bundled database hook creates a database when `DB_CREATE=true`. New databases have a readable prefix and a 12-character hash of the original repository and branch names. For example, `example-app` and `feature/login` use `example_app__feature_login__4912dd0d3e6b`. An alias changes the readable prefix. MySQL names stay within 64 characters.

### Migration plan for existing folders, sites and databases

Grove applies the new names on creation. Existing worktrees use their registered Git paths. The per-worktree `grove-database` record takes priority, followed by a literal `DB_DATABASE` in the worktree’s `.env`. A legacy worktree at its original standard path can still use its old generated name.

1. Inventory one repository at a time with `grove ls <repo> --json` and `grove info <repo> <branch> --json`. Record the Git path, actual Herd link targets (including subdomains), URL, database and any live-site selector. Check for another repository using each name.
2. Leave shared or unverified names in place until an owner confirms every consumer. For an optional rename, preview the proposed names with `grove add <repo> <branch> --dry-run`. Check the destination folder, Herd links, certificates and database are available. Schedule a maintenance window and verify backups of local files and the database.
3. Move one confirmed worktree with `grove move <repo> <branch> <new-folder>`. The move preserves the database record. Verify the Git branch, both Herd link targets, TLS, application URL and live-site selector before changing another worktree. Repoint subdomain links and the selector explicitly if needed.
4. Database renaming is optional and independent. The database administrator can create a new database and copy the verified backup into it during the window. Check the copy, point the worktree’s `.env` and Git-side `grove-database` record at it, then verify the application reads and writes to the intended database. Keep the old database and backups for rollback.
5. If verification fails, restore the previous selectors, application settings and database record, and return the folder and its owned Herd links to their recorded locations. Retire an old site or database only once every recorded consumer has moved and its owner approves.


---

## Contributing & Testing

> **Never edit the `grove` file directly.** It is a generated artifact, built from the modular sources in `lib/` by `./build.sh`. Make your changes in `lib/`, then run `./build.sh` to regenerate `grove`.

> The `--json` output is a documented **data contract** consumed by the grove-app desktop application. Validate any change to a JSON command before committing (e.g. `./grove repos --json | python3 -c "import json,sys; json.load(sys.stdin)"`).

```bash
# Run all tests (shellcheck + unit + integration)
./run-tests.sh

# Run specific categories
./run-tests.sh unit
./run-tests.sh integration
./run-tests.sh lint
```

Install BATS: `brew install bats-core`. For the full contributor workflow, see the [Advanced Guide](docs/guides/advanced.md).

---

*Built by [Danny Harding](https://github.com/dannyharding10). Contributions welcome.*
