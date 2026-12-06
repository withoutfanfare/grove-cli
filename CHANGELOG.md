# Changelog

All notable changes to the `grove` Git Worktree Manager will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added
- **`grove lock <repo> <branch> [reason]` and `grove unlock <repo> <branch>`** - Mark a worktree you are still working on so nothing removes it by mistake. Uses Git's own worktree lock, so Git, `grove prune`, Codex and other tools respect it too. `grove ls` shows it, and `ls --json` gains `locked` and `lock_reason`. `grove unlock <repo>` with no branch still clears stale `index.lock` files
- **`grove lock` and `grove unlock` take `--path=<folder>`** - Acts on that exact folder. With a branch, it refuses if the branch is no longer checked out there, so a branch moved to another folder is not locked or unlocked by mistake. Without a branch (pass `''` to give a lock reason), it locks or unlocks a detached worktree
- **The removal check reports locks** - `wt-removal-check` blocks a locked worktree and names the reason, so agents that check before deleting stop as well

### Changed
- **`grove rm` refuses a locked worktree, whatever the flags** - It fails with `WORKTREE_LOCKED` (exit 6). Previously `rm -f` unlocked a worktree locked by another tool (such as Supacode) and removed it anyway; a lock now means "do not remove". Unlock it first

### Fixed
- **No false "mismatch" on short folder names** - A worktree made with `grove add --dir` (or in a repository without a per-worktree database record, such as one with a shared database) was always flagged as a mismatch. Grove now reads the worktree's own HEAD log, and only a real branch switch counts

## [4.2.1] - 2026-11-03

### Fixed
- `pull` and `sync` no longer fail with `DATABASE_UNKNOWN` on a worktree with no recorded database, such as an agent worktree in a custom folder. Neither touches a database, so they update the worktree and skip their `post-pull`/`post-sync` hooks, with a warning, rather than run them against a guessed database. Git failures still fail.

## [4.2.0] - 2026-11-03

### Added
- Non-mutating `prune-plan`, confirmed-scope `prune-execute` and read-only `removal-check` JSON commands for the desktop app.
- A maintained removal checker embedded in the single-file distribution; failed Git queries, malformed leases and locks block automated removal.
- Per-worktree comparison refs, commits, thresholds and observation times; failed comparisons remain unknown.

- **`grove rm --path=<path> <repo>`** - Removes a detached worktree by its folder. A detached worktree has no branch, and `rm` only accepted a branch name, so detached worktrees could not be removed through Grove at all. The path must be a registered, detached worktree of that repository; a worktree on a branch is still removed by its branch, and the removal gate and hooks run as usual
- **`GROVE_SKIP_PUSH` template flag** - `grove add` has always pushed a brand-new branch to `origin` the moment the worktree exists, with no way to opt out. A template can now set `GROVE_SKIP_PUSH=true` to keep the branch local: `add` prints the `git push -u origin <branch>` it skipped, and `--dry-run` shows the flag and the skipped step. The default is unchanged. Like the other skip flags it belongs in the template - loading a template resets it, so an exported value only counts when no template is used
- **`grove fetch [repo]`** - Refreshes a repository's remote-tracking refs and nothing else: `git fetch --all --prune`, no checkout, no merge, no rebase, so it is safe to run on a timer against a repository somebody is working in. Fetching was already a step inside `pull`, `sync` and `status`, but there was no way to ask for just it — and the Grove desktop app had been calling `grove fetch` all along to keep ahead/behind counts honest between actions, against a command that did not exist. Every call failed and the counts silently went stale. Auto-detects the repository from the current worktree, honours the fetch cache (`GROVE_FETCH_CACHE_TTL`, bypassed by `--no-cache`/`--refresh`), and — unlike `pull`/`sync`, which warn and carry on against local refs — treats a failed fetch as a failure, because here refreshing *is* the job and a caller polling on a timer has to be able to tell a real refresh from a no-op

### Fixed
- Configuration reports use the CLI's effective repository values and selected global file, preserving environment precedence.
- Pruning uses Git's checked-out-branch protection and excludes the comparison base. The build preserves executable permissions and exits successfully after atomic replacement.
- **`grove rm -f` no longer depends on the database** - A forced removal refused with `DATABASE_UNKNOWN` whenever Grove could not tell which database belonged to the worktree, as with worktrees made by other tools (Codex) that have no `.env` and no recorded database. Removing them from the Grove app failed for every one. A forced removal now goes ahead with a warning and skips the database backup and drop, so it never acts on a guessed database name. Without `-f` the refusal is unchanged and now mentions `-f`
- **Recent worktrees preserve custom URLs containing pipes** - URLs are kept outside the sortable records, preserving complete values and worktree identity without changing the JSON shape
- **Existing worktree commands require exact Git identity** - Commands no longer fall back to a computed folder for existing worktrees. Slash/dash, case, missing-branch, detached, and folder-alias mismatches now fail before hooks or mutations; computed paths remain available for creation
- **Database identity survives worktree aliases and moves** - New worktrees persist the selected database in their per-worktree Git administrative directory. Legacy worktrees use a literal `DB_DATABASE` from `.env`, or the canonical branch-derived value only when the folder is unambiguous; renamed or aliased legacy folders without either record now fail closed with `DATABASE_UNKNOWN`
- **Lifecycle JSON remains parseable** - New-branch `add --json` notices no longer contaminate stdout, and dirty `rm --json` requests fail without prompting (now `REMOVAL_BLOCKED`, see Changed). Successful result and error shapes remain unchanged
- **`exec-all --all-repos` retains the executable** - Global flag parsing no longer causes the first command argument to be consumed before execution
- **`grove ls` no longer stalls on repos with many worktrees** - the per-worktree work (git status, ahead/behind, health) ran one worktree at a time, so the wait grew in step with the worktree count. A repo with fourteen took 15–17s warm and ~30s on a cold cache, which reads as a hang rather than as slowness — the Grove desktop app appeared to freeze when such a repo was selected. That work now runs concurrently, bounded by the new `GROVE_STATUS_PARALLEL` (default 8), which roughly halves it: 15.4–17.2s to 7.8–8.5s on the same repo, measured as interleaved serial/parallel runs. It is a bit over 2× rather than 8× because what remains is dominated by process volume and by contention on the one object store every worktree shares. A single-worktree repo is unaffected (0.81s to 0.79s). Output is unchanged: results are indexed by input position and replayed in that order, so the text table and the JSON array keep exactly the ordering the serial walk produced, and row numbers still follow input position rather than whichever worktree finished first. `GROVE_STATUS_PARALLEL` is deliberately separate from `GROVE_MAX_PARALLEL`, which bounds *mutating* operations against a remote; set it to `1` to restore the old serial walk
- **Per-worktree base refs** - the base ref is now stored in each worktree's own git administrative directory (`git rev-parse --git-path grove-base`) instead of `git config --local grove.base`. On a bare-repository layout `--local` resolves from the *common* config, so every linked worktree read the same value and a worktree's real base was silently replaced by whichever one was written last. The legacy `grove.base` config is no longer read or written: a worktree with no sidecar falls back to `DEFAULT_BASE`. `extensions.worktreeConfig` is never enabled
- **`grove repair <repo> --json`** - The repair command now honours `--json`, emitting a single RepairResult object (`success`, `repo`, `issues_found`, `issues_fixed`, `message`) for the Grove desktop app; `success` is false when issues were found but not fixed, and repairing all repositories with `--json` is rejected as unsupported
- **Usable aliases and groups** - Aliases and groups now resolve at the point of use. `grove code/open/cd/switch <alias>` resolves an alias to its repo (a real repository of the same name always wins), and `grove build-all @group` / `grove exec-all @group <cmd>` expand a group to its member repos
- **`grove report <repo> [--output <file>]` from the CLI** - The markdown status report now renders real multi-line output to stdout, or writes to a file with `--output`
- **`grove version`** - The bare `version` word now works alongside `-v`/`--version`
- **`services doctor` checks scheduler LaunchAgents** - Doctor now verifies each app's `com.<app>.scheduler.plist` is loaded in `launchctl`, completing parity with the retired devctl doctor; apps without a plist are noted as having no scheduler configured
- **`services status --json`** - New machine-readable status contract for the Grove desktop app: one object with `supervisor_running`/`redis_running` plus a per-app array (`current_worktree`, raw `supervisor_status` state word or `NOT_CONFIGURED`/`null`, `scheduler_loaded`); supports filtering to a single app and queries `supervisorctl`/`launchctl` once regardless of app count
- **`services switch <app> <worktree>`** - Points the app's `-current` symlink at a different worktree with a full service cycle (stop → repoint → `config:clear` → start), porting the last remaining devctl capability; validates the worktree name and refuses to clobber a non-symlink
- **`grove add <repo> <branch> --dir <name>` (alias `--as`)** - Custom worktree folder name. The folder, Herd URL and database derive from `<name>` (slugified) instead of the branch, while the checked-out git branch stays the real branch. Lets an existing long-named branch live in a short folder so the `.test` domain stays within the SSL length cap

### Changed
- **`grove rm` runs the worktree removal gate** - before the pre-rm hooks and before git touches anything, `rm` asks `wt-removal-check` whether removing the worktree would lose anything: uncommitted changes, commits no remote has, or a live agent session working there. A block prints exactly what would be lost. `-f` does not bypass it (forcing git and accepting the loss of unsaved work are different decisions): interactively the loss is shown and you are asked `Remove anyway? [y/N]`; with `--json` the removal fails with `REMOVAL_BLOCKED` (exit 6) and the loss in the message, and there is no override. A missing `wt-removal-check` also refuses, because "no gate ran" and "the gate passed" must never look alike; point `GROVE_REMOVAL_CHECK_BIN` at it if it lives somewhere unusual. This replaces both the `-f`-skippable uncommitted-changes prompt and the Worktree Ledger gate (see Removed)
- **Repo-specific hooks now interleave with global hooks** - Global `<hook>.d/*.sh` and repo-specific `<hook>.d/<repo>/*.sh` scripts run as one merged sequence ordered by script filename (numeric-aware), so a repo hook numbered `02-` runs between global `01-` and `03-` hooks; identical filenames run global first, then repo. Previously all global hooks ran before any repo-specific hooks, so env-dependent globals (migrations, email sanitisation) executed before the repo hooks that provide the real `.env` and database import. The bundled `myapp` examples are renumbered to their true sequence positions (`02-symlink-env`, `04-import-database`, `05-symlink-storage`, `08a-seed-data`)
- **Pre-hooks are now gating** - A `pre-add`, `pre-rm`, or `pre-move` hook that exits non-zero now aborts the operation, honouring the documented veto. Post-* hooks remain advisory (warn only)
- **Transactional `add`, `clone`, and `move`** - A failure partway through these operations now rolls back partial state instead of leaving a half-created worktree
- **Database lifecycle is hook-delegated, not automatic** - `DB_CREATE` and `DB_BACKUP` now gate the reference helpers invoked by lifecycle hooks (see `examples/hooks/`); grove no longer touches databases out of the box on `grove add`
- **`DB_BACKUP_DIR` default standardised** to `~/.grove/backups` across code, help text, and documentation
- **`services apps --json` honours `--pretty`** - The command now routes through the shared JSON formatter like every other JSON command

### Removed
- **The Worktree Ledger integration** - `grove rm` no longer consults Waypoint's `way` CLI, `add` no longer registers worktrees and `move` no longer reconciles them, and the `ledger` object is gone from `ls --json` and `status --json`. With it go `--ledger-ack`, `LEDGER_INTEGRATION`, `GROVE_WAY_BIN`, the `GROVE_LEDGER_ACK` hook variable and the `LEDGER_BLOCKED` and `DIRTY_WORKTREE` error codes, all replaced by the removal gate (see Changed). `GROVE_FORCE` is still exported to hooks

### Fixed
- **Bulk-ops danger guard covers more block devices** - The destructive-command check before `exec-all`/`build-all` now also prompts for redirection to `/dev/vd*`, `/dev/xvd*`, `/dev/md*`, `/dev/mapper/*`, and `/dev/dm-*` devices, not just macOS/SCSI/NVMe names
- **Storage guard refuses dirty `.gitignore` sentinels** - The `02a-guard-local-storage.sh` pre-removal hook now blocks removal when a tracked `storage/app` `.gitignore` has staged or unstaged changes, so local edits cannot be silently discarded
- **Composer hook reads quoted and commented `APP_KEY` values correctly** - Values such as `APP_KEY="" # comment` are now parsed like the config loader (closing quote ends the value, unquoted values lose a trailing ` # comment`), so an effectively empty key triggers `key:generate` and a real key with a trailing comment is preserved
- **`grove rm -f` removes worktrees locked by other tools** - A worktree locked with `git worktree lock` (as the Supacode CLI/app does on every worktree it creates) refuses a single `--force`, so `grove rm -f` aborted with `cannot remove a locked working tree`. With `-f` the user has asked for removal regardless, so grove now unlocks and retries automatically; this also unblocks the Grove desktop app, which shells out to the same `grove rm`
- **Site name ignored the subdomain when sizing the Herd domain** - `site_name_for()` capped only the site label (≤59 chars) and was blind to the `GROVE_URL_SUBDOMAIN` prefix and `.test` suffix, so a repo with a subdomain (e.g. `GROVE_URL_SUBDOMAIN=charity-meals`) could produce a ~78-char hostname that breaks Herd SSL. The label budget is now derived from a full-hostname ceiling (`GROVE_MAX_HOSTNAME`, default 60) minus the subdomain prefix, `.test`, and a safety buffer, so `[<subdomain>.]<label>.test` stays within Herd's limit; over-long branches still truncate to a `-<hash>`-suffixed label and the worktree folder name continues to match the URL label. Existing worktrees are unaffected (forward-only)
- **Repair integrity check covered every worktree but the last** - The porcelain parsing loop dropped the trailing blank line, so the final worktree of each repository was never integrity-checked; it is now included
- **Repair no longer leaks `gitdir_content='...'` onto stdout** - A `local` re-declaration inside the integrity loop made zsh print the variable's previous value from the second worktree onward, corrupting machine-readable output
- **`grove add --dry-run` preview now recognises remote-only branches** - The preview only checked for a local branch, so a branch that existed only on the remote was previewed as "Create new branch + Push branch to remote". It now also checks the remote and shows "existing remote branch (tracking, no push)", matching what the real `add` does
- **`grove rm --json` reports outcomes, not requests** - The `db_dropped` field is renamed `db_drop_requested` (database drops are hook-delegated, so grove reports only the request), and `branch_deleted` now reflects the real deletion result rather than the request flag
- **`grove config --json` always emits bare booleans** - Config values such as `DB_CREATE` and `HERD_ENABLED` are normalised to strict `true`/`false`, preventing invalid JSON in downstream consumers
- **`grove dashboard --json` rejected** - The interactive dashboard no longer emits terminal escape sequences when `--json` is passed
- **`share-deps` dispatch cleaned up** - The dispatcher no longer advertises subcommands it cannot run
- **Slugification and validation hardened** - Branch slugs and git-ref validation handle more edge cases consistently across path, host, and database generation
- **`parallel_run` stdin fix** - Parallel operations no longer deadlock or inherit unexpected stdin in bulk and JSON flows
- **zsh special-parameter shadowing across `lib/`** - Several functions declared `local` variables named after zsh special parameters: `path` (`check_disk_space`, `lookup_worktree_path`), `status` (services doctor), `prompt` (the fzf branch/repo/worktree selectors) and `options` (`suggest_similar`). Shadowing `path` clobbered `$PATH` inside the function, breaking `grove add` with `command not found: tail`/`awk` in shells where those tools were not already command-hashed (fresh non-interactive shells, cron, CI) — it only appeared to work interactively because the commands were pre-hashed. All offenders were renamed (`target_path`/`wt_path`/`proc_status`/`prompt_text`/`candidates`), and `tests/lint-zsh-special-vars.sh` now guards the whole class statically as part of the suite. The bash test-mirrors cannot catch this because these names are not special in bash
- **Health issues split correctly in JSON output** - `grove health --json` now emits one issue object per finding; previously zsh's no-word-split default joined all of a worktree's findings into a single comma-separated message (and the per-worktree `issues` array had the same flaw)
- **`services add` options were rejected by the global flag parser** - `--system-name=`, `--services=`, `--supervisor=`, and `--domain=` died with "Unknown flag" before ever reaching the subcommand, making them unusable; they now pass through like `--template=` and `--output`
- **`services doctor` no longer leaks debug text** - `local` re-declarations inside the symlink and supervisor-process loops made zsh print `system_name=...`/`proc_status='...'` lines between results from the second app onward
- **Services commands work in minimal environments** - `grove services` now appends the Homebrew bin directories to `PATH` when missing, so daemon checks and start/stop/restart work from the Grove desktop app's sidecar, cron, and launchd contexts where `brew`/`supervisorctl`/`redis-cli` were previously "command not found" and every check falsely reported Not running
- **Horizon check works with Herd-only PHP in minimal environments** - The services `PATH` repair now also appends Laravel Herd's bin directory and exports the `HERD_PHP_<ver>_INI_SCAN_DIR` variables Herd's shell rc normally sets. On machines with no Homebrew PHP, the Horizon status check previously reported "Unknown (php not installed)" from the Grove desktop app's sidecar, cron, launchd, and plain SSH contexts — and even with `php` resolvable, Herd PHP without its ini scan dir exits silently, which would misreport running workers as Inactive. Scan-dir variables already set to a non-empty value are never overridden

### Documentation
- **Full documentation audit and rewrite** - Every user- and contributor-facing document (README, the four guides, both reference docs, CONTRIBUTING, and the hooks examples README) was audited against `lib/` source and rewritten for completeness, accuracy, and clarity. Notable corrections: the `grove setup` wizard (seven sections; it *suggests* rather than runs `grove doctor`), the `grove changes --json` shape, the config-key vs `GROVE_*` environment-variable namespaces, and numeric (not alphabetical) hook ordering. Removed an invented `GROVE_SKIP_DEVCTL` config key, and added intros, glossaries, and tables of contents throughout
- **Documentation index refreshed** - `docs/README.md` now links every current guide and reference with a one-line summary, and separates current docs from archived planning artefacts

## [4.1.0] - 2026-01-10

### Added
- **Defensive Laravel hooks** - New example hooks that prevent silent first-boot failures on fresh worktrees:
  - `post-add.d/04-laravel-scaffold.sh` - Creates missing Laravel runtime directories (`bootstrap/cache`, `storage/framework/{cache/data,sessions,testing,views}`, `storage/logs`) before composer runs. Defensive against repos whose `.gitignore` excludes these directories outright instead of using the Laravel convention of ignoring contents but tracking a `.gitignore` sentinel
  - `post-add.d/01a-inherit-db-from-primary.sh` - When `DB_CREATE=false`, syncs `DB_DATABASE` from the primary worktree's `.env` so new worktrees do not inherit stale `.env.example` defaults
  - `pre-add.d/00-laravel-preflight.sh` - First pre-add example hook. Warns (non-blocking) when a Laravel repo is missing its `_laravel` hook link, env template, or primary worktree, and prints exact fix commands
  - `post-add.d/_laravel/` - Shared, opt-in Laravel hook set (env template copy, storage symlink, DB import, extended env config) that repos symlink into via `link-repo.sh`
  - `setup-laravel-repo.sh` - Idempotent one-shot onboarder for new Laravel repos: links hooks, snapshots `.env` template, ensures shared storage exists
- **`grove services` command** - Optional service management for Laravel apps using Supervisor, Horizon, Reverb, and scheduled tasks. Entirely opt-in -- invisible if no apps are registered
  - `grove services add <name>` - Register an app with configurable services, supervisor process, and domain
  - `grove services remove <name>` - Unregister an app
  - `grove services apps` - List registered apps (supports `--json`)
  - `grove services status [app]` - Show service status (supervisor, horizon, scheduler)
  - `grove services start/stop/restart <app|all>` - Control services
  - `grove services horizon <app>` - Open Horizon dashboard in browser
  - `grove services logs <app> [type]` - Tail horizon, reverb, scheduler, or queue logs
  - `grove services doctor` - Check service dependencies (brew, PHP, redis, supervisor)
  - Config stored in `~/.grove/services/apps.conf` (pipe-delimited format)
- **Installer improvements** - `install.sh` now creates `~/.grove/templates`, `~/.grove/aliases`, `~/.grove/groups`, `~/.grove/services` directories and `~/.grove/hooks/post-switch.d/`
- **DevCTL migration** - Installer detects existing `~/.devctl/apps.conf` and offers one-click migration to `~/.grove/services/apps.conf`
- **Tab completion** for `grove services` subcommands
- **16 new unit tests** for services module config parsing and validation helpers
- **`post-switch` hook documented** in help text and README hooks table
- **`pre-move` and `post-move` hooks documented** in README hooks table
- **`grove changes` command** - List uncommitted file changes for a worktree with coloured status indicators (M=modified, A=added, D=deleted, ?=untracked). Supports `--json` output for integration with external tools
- **`grove move` command** - Rename a worktree's directory (and its Herd site, SSL, and `APP_URL`) without recreating it
- **`grove setup` command** - Interactive first-run wizard that creates `~/.groverc`
- **`grove log` JSON output** - Added `--json` flag to output commit history as structured JSON with sha, message, author, and date fields
- **`grove log -n` flag** - Control the number of commits shown (e.g., `grove log repo branch -n 10`). Default changed from 20 to 5 for more focused output
- **Enhanced `grove ls --json` output** - Added new fields for better worktree state visibility:
  - `lastAccessed` - ISO 8601 timestamp of last filesystem modification
  - `merged` - Boolean indicating if branch is fully merged into base
  - `stale` - Boolean indicating if branch is >50 commits behind base

### Changed
- **Rebranded from `wt` to `grove`** - The tool has been renamed from `wt` (wt-worktree-manager) to `grove` (grove-cli). All commands, environment variables, config files, and directory paths have been updated:
  - Command: `wt` → `grove`
  - Config file: `~/.wtrc` → `~/.groverc`
  - Config dir: `~/.wt/` → `~/.grove/`
  - Environment variables: `WT_*` → `GROVE_*`
  - Git config: `wt.base` → `grove.base`
  - Completion script: `_wt` → `_grove`
- **Post-switch hook rewritten** - `02-devctl-restart.sh` now uses `grove services restart` instead of hardcoded devctl calls. Idempotent -- exits silently if app not registered
- **README alias examples** updated from `wt` prefix (`wts`, `wtl`, `wtc`, `wtcd`) to `g` prefix (`gs`, `gl`, `gc`, `gcd`)

### Security
- **Command Injection Fixes** - Fixed critical command injection vulnerabilities in parallel execution, transaction rollback, and alias targets
- **Password Protection** - Database operations now use `MYSQL_PWD` environment variable instead of command-line arguments to prevent password exposure in process listings
- **Input Validation** - Added comprehensive validation for git references, null bytes, and config values to prevent injection attacks
- **Safe Evaluation** - Replaced dangerous `eval` calls with safer execution methods

### Changed

#### New Directory Structure
- **Worktree paths** - Changed from `~/Herd/<repo>--<branch-slug>/` to `~/Herd/<repo>-worktrees/<site-name>/`
  - Main branches (staging/main/master) use repo name: `~/Herd/myapp-worktrees/myapp/`
  - Feature branches use feature name only: `~/Herd/myapp-worktrees/login/` (for `feature/login`)
  - Keeps worktrees organised by repository in subdirectories
- **Site names** - Simplified from `repo--branch-slug` to just the feature name
  - Example: `feature/sms-unsubscribe` → `sms-unsubscribe.test` (was `myapp--feature-sms-unsubscribe.test`)
  - SSL-compatible: Names are automatically truncated with hash suffix if over 59 characters
- **Herd integration** - Updated hooks to use `herd link` before `herd secure` (required for subdirectory worktrees)

### Added
- **`wt restructure`** - New command to migrate existing worktrees to the new directory structure

### Fixed
- **Race conditions** - Fixed race conditions in parallel operations that could cause lost results
- **Regex compatibility** - Fixed regex syntax errors to ensure compatibility with all zsh versions
- **Database names** - Fixed bounds checking to prevent invalid truncation of short database names
- **Cleanup reliability** - Worktree creation failures now reliably clean up partial directories and Herd configs
- **Overflow checks** - Added protection against integer overflow in commit age calculations
- **Arithmetic with `set -e`** - Hardened arithmetic operations to prevent script exits when expressions evaluate to zero (e.g., using `var=$((var + 1))` instead of `((var++))`)
- **Debug output leaks** - Fixed duplicate local variable declarations causing debug output in git cache functions
- **APP_URL extraction** - Improved `.env` parsing to handle leading whitespace before `APP_URL` declarations
- **Branch name sanitisation** - Automatically strips `origin/` prefix from branch names to prevent user input errors
- **Fetch refspec** - Fixed branch fetching to use wildcard refspec ensuring all remote branches are available

### Added

#### Structured Error Handling
- **JSON error responses** - `die_json()` and `error_exit()` provide structured error output with error codes for scripting
- **Error codes** - Consistent error codes across all commands: `INVALID_INPUT`, `INVALID_REPO`, `INVALID_BRANCH`, `REPO_NOT_FOUND`, `WORKTREE_NOT_FOUND`, etc.
- **Exit codes** - Meaningful exit codes (1 for general errors, 2 for input validation errors)

#### New Commands
- **`wt dashboard`** - Visual overview of all repositories with health grades, worktree counts, and status indicators
- **`wt info [repo] [branch]`** - Detailed information about a worktree (path, URL, database, health score, sync status)
- **`wt recent [limit]`** - List recently accessed worktrees sorted by access time (default: 5)
- **`wt clean [repo]`** - Remove `node_modules/` and `vendor/` from inactive worktrees (>30 days) to save disk space
- **`wt alias`** - Manage branch aliases for quick access:
  - `wt alias set <name> <repo> <branch>` - Create an alias
  - `wt alias list` - List all aliases
  - `wt alias remove <name>` - Delete an alias
- **`wt upgrade`** - Self-update command that pulls the latest changes and rebuilds locally
- **`wt version --check`** - Check for available updates without installing
- **`wt summary [repo] [branch] [base]`** - Comprehensive overview of worktree status vs base branch including commit counts, uncommitted changes, recent commits, and diff statistics. Supports `--json` output
- **`wt config`** - Output current configuration as JSON for debugging and scripting
- **`wt branches <repo>`** - List all available branches (local and remote) with worktree status indicators
- **`wt group`** - Manage repository groups for bulk operations:
  - `wt group add <name> <repo1> <repo2> ...` - Create a group
  - `wt group rm <name>` - Remove a group
  - `wt group show <name>` - Show group members
  - `wt group list` - List all groups
- **`wt share-deps`** - Share `vendor/` and `node_modules/` across worktrees to save disk space:
  - `wt share-deps enable [repo]` - Enable dependency sharing
  - `wt share-deps disable [repo]` - Disable and restore local copies
  - `wt share-deps status [repo]` - Show sharing status and space savings

#### Performance Optimisations
- **Git status batching** - Collects worktree statuses in a single pass and caches results for O(1) lookups
- **Associative array lookups** - Replaced O(N²) branch matching loops with O(1) associative array lookups
- **Zsh-native JSON parsing** - Uses Zsh regex instead of spawning grep/cut/sed subprocesses
- **Fetch caching** - Caches git fetch results for 30 seconds to avoid redundant network calls between sequential commands
- **Date caching** - Caches `date +%s` at command start to avoid repeated subprocess spawns
- **`--no-cache` flag** - Bypass fetch cache and always fetch fresh from remote
- **`--refresh` flag** - Clear fetch cache before running command

#### Base Branch Tracking
- **Per-worktree base ref** - Each worktree can store its base branch (e.g., `staging`, `main`) for use in sync, diff, log, and summary commands
- **Automatic detection** - Base branch is auto-detected when creating worktrees and stored in `.wt-base` file
- **Consistent defaults** - All commands that compare against a base now use the worktree's stored base or fall back to `DEFAULT_BASE`

#### Herd Integration Improvements
- **Automatic service restart** - Herd nginx is gracefully reloaded after adding or removing worktrees
- **AppleScript integration** - Herd application is cleanly restarted when needed for configuration changes to take effect
- **Orphaned site cleanup** - Improved detection and removal of stale symlinks for linked sites

#### Health Score System
- **A-F grades** for worktree health based on:
  - Commits behind base branch (max -30 points)
  - Uncommitted changes (max -20 points)
  - Days since last commit (max -25 points)
  - Merge status (max -10 points)
  - Untracked files (max -5 points)
- Visible in `wt health`, `wt dashboard`, and individual worktree displays
- Coloured output: A/B (green), C/D (yellow), F (red)

#### Multi-Repository Operations
- **`--all-repos` flag** - Apply operations across all repositories:
  - `wt pull-all --all-repos` - Pull all worktrees in all repos
  - `wt build-all --all-repos` - Build all worktrees in all repos
  - `wt exec-all --all-repos <cmd>` - Execute command in all repos

#### Branch Naming Validation
- **Configurable branch patterns** - Set `BRANCH_PATTERN` in config to enforce naming conventions
- **Auto-suggestions** - When a branch name doesn't match the pattern, helpful suggestions are provided
- **`--force` bypass** - Use `-f` to bypass pattern validation when needed

#### Code Modularisation
- **Modular architecture** - The 3,162-line monolithic script has been refactored into 18 focused modules in `lib/` for better maintainability
- **Build system** - `build.sh` concatenates modules into a single `wt` file for distribution
- **Module structure**:
  - `lib/00-header.sh` - Version, global defaults, flags
  - `lib/01-core.sh` - Config loading, colours, output helpers
  - `lib/02-validation.sh` - Input validation, security checks
  - `lib/03-paths.sh` - Path resolution, URL generation
  - `lib/04-git.sh` - Git operations, branch helpers
  - `lib/05-database.sh` - MySQL operations
  - `lib/06-hooks.sh` - Hook system with security verification
  - `lib/07-templates.sh` - Template loading
  - `lib/08-spinner.sh` - Progress indicators
  - `lib/09-parallel.sh` - Parallel execution framework
  - `lib/10-interactive.sh` - Interactive wizard
  - `lib/11-resilience.sh` - Retry logic, transactions, lock cleanup
  - `lib/commands/*.sh` - Command implementations

#### Interactive Mode
- **`wt add --interactive` / `-i`** - Guided worktree creation wizard with 5 steps:
  1. Repository selection (fzf picker)
  2. Base branch selection (fzf picker)
  3. Branch name input with live preview (path, URL, database)
  4. Template selection (optional fzf picker)
  5. Confirmation with full summary
- Requires fzf to be installed

#### Progress Indicators
- **Spinner animation** - Braille-pattern spinner for long operations
- `spinner_start "message"` / `spinner_stop "ok|fail|skip"` - Background spinner control
- `with_spinner "message" command...` - Wrap commands with progress indication
- Step progress indicator for multi-step operations

#### Parallel Operations
- **`wt build-all <repo>`** - Run `npm run build` on all worktrees
- **`wt exec-all <repo> <command>`** - Execute any command across all worktrees
- Configurable concurrency via `WT_MAX_PARALLEL` environment variable (default: 4)

#### Resilience Improvements
- **`wt repair [repo]`** - Scan for and fix common issues:
  - Prunes orphaned worktree entries
  - Removes stale git index locks
  - Checks for missing `.git` files in worktrees
- **Retry logic** - `with_retry <max_attempts> <command>` with exponential backoff
- **Transaction pattern** - Rollback support for failed multi-step operations
- **Disk space checks** - Pre-flight checks before operations
- **Lock cleanup** - Automatic detection and removal of stale index locks (>5 min old)

### Changed
- **Version 4.0.0** - Major version bump for architectural changes
- **Help text** - Updated to show new commands and flags
- **Default parallel limit** - 4 concurrent operations (configurable via `WT_MAX_PARALLEL`)

### Removed
- **`wt fresh-all`** - Removed due to destructive nature (runs `migrate:fresh` on all worktrees). Use `wt exec-all <repo> "php artisan migrate:fresh --seed"` if needed.

### Fixed
- **Zsh local variable re-declaration bug** - Fixed spurious debug output appearing in `grove dashboard`, `grove recent`, and other commands with loops. The issue was caused by zsh printing previous values when `local var; var=value` is re-declared inside a loop. Variables are now declared before loops or combined into a single declaration across `lib/03-paths.sh`, `lib/04-git.sh`, `lib/09-parallel.sh`, `lib/12-deps.sh`, and `lib/commands/*.sh`.
- **Variable name conflicts** - Fixed `path` variable colliding with zsh's special `$path` array (lowercase PATH). Renamed to `wt_path` throughout.
- **Recent command folder reference** - Fixed `wt recent` using wrong variable (`${path:t}` instead of `${wt_path:t}`) for folder name extraction.

### Developer Notes
- Modules are sourced in dependency order (00 through 99)
- Each module is self-contained with its shebang stripped during build
- Tests continue to work against the built `wt` file
- Development workflow: edit modules in `lib/`, run `./build.sh`, test with `./wt`

## [3.9.0] - 2025-12-25

### Added
- **`--dry-run` flag for `wt add`** - Preview worktree creation without executing (shows path, URL, database, template settings)
- **`--pretty` flag for JSON output** - Colourised, formatted JSON output for better readability
- **Template listing in help** - Available templates now shown when running `wt --help`
- **"Did you mean?" suggestions** - Helpful suggestions when template names are mistyped
- **Shellcheck integration** - Run `./run-tests.sh lint` for static analysis
- **19 new integration tests** - Command-line parsing, help output, and validation tests
- **187 total tests** - Expanded from 168 to 187 tests

### Changed
- **Consolidated validation functions** - `validate_identifier_common()` helper reduces code duplication
- **Better error messages** - Template not found errors now suggest similar names
- **Help text improvements** - New flags documented, template usage examples added

### Fixed
- Empty validation in both repo/branch and template name validation now checked first

## [3.8.1] - 2025-12-25

### Security
- **Template path traversal prevention** - Template names are now validated to prevent path traversal attacks (e.g., `../etc/passwd`)
- **Template variable injection prevention** - `WT_SKIP_*` variables in templates now only accept `true` or `false` values, preventing command injection
- **Template flag validation** - `--template` and `-t` flags now validate that a non-empty template name is provided

### Fixed
- **Date calculation edge cases** - Future timestamps (from clock skew) are now handled gracefully in age calculations
- **JSON escaping completeness** - Added escaping for `\r`, `\f`, `\b` control characters

### Added
- **Template security tests** - 28 new tests covering path traversal, injection attacks, and input validation
- **168 total tests** - Expanded test suite from 137 to 168 tests

### Changed
- Template name validation now checks for empty names before other validation rules

## [3.8.0] - 2025-12-25

### Added

#### Automated Testing Framework
- **BATS test suite** - Comprehensive automated tests using Bash Automated Testing System
- **137 unit tests** covering:
  - Input validation (`validate_name`) - security-critical path traversal, git flag injection
  - Branch slugification (`slugify_branch`, `extract_feature_name`)
  - Database naming (`db_name_for`) - MySQL 64-char limit, hash suffix
  - URL generation (`url_for`, `wt_path_for`)
  - JSON escaping (`json_escape`)
  - Config parsing security (whitelist enforcement)
- Run tests with `./run-tests.sh` or `./run-tests.sh unit` / `./run-tests.sh integration`

#### Enhanced Status Dashboard
- **AGE column** - Shows human-readable age of last commit (1d, 2w, 3mo, 1y)
- **MERGED column** - Shows ✓ if branch is fully merged into base, - if not
- **STALE indicator** - Red 🔴 marker for branches >50 commits behind base
- **Inactive highlighting** - Yellow age display for branches >30 days since last commit
- **JSON output** - `wt status <repo> --json` for scripting with new fields: `stale`, `age`, `age_days`, `merged`

#### Worktree Templates
- **`wt templates`** - List available templates with descriptions
- **`wt templates <name>`** - View detailed template configuration
- **`wt add --template=<name>`** or `-t <name>` - Apply template when creating worktree
- **Template format** - Simple key=value files in `~/.wt/templates/` that set `WT_SKIP_*` variables
- **Example templates included**:
  - `laravel.conf` - Full Laravel setup (database, composer, npm, migrations)
  - `node.conf` - Node.js projects (npm only, skip PHP/database)
  - `minimal.conf` - Git worktree only, skip all setup hooks
  - `backend.conf` - Backend API work (PHP + database, skip npm/build)

### Changed
- Version bump to 3.8.0

## [3.7.0] - 2025-12-25

### Changed
- **Generic worktree manager** - Refactored `wt` to be a framework-agnostic git worktree manager. All Laravel-specific functionality (database creation, composer install, npm, Herd securing, migrations) has been moved into optional hooks
- **Hook-based architecture** - Worktree setup is now fully customisable via lifecycle hooks in `~/.wt/hooks/`. Install the example hooks for Laravel projects, or create your own for any framework

### Added
- **Comprehensive example hooks** for Laravel projects:
  - `00-register-project.sh` - Register worktree in `~/.projects` for quick navigation
  - `01-copy-env.sh` - Copy `.env.example` to `.env`
  - `02-configure-env.sh` - Set `APP_URL` and `DB_DATABASE` in `.env`
  - `03-create-database.sh` - Create MySQL database
  - `04-herd-secure.sh` - Secure site with Herd HTTPS
  - `05-composer-install.sh` - Run `composer install` + generate app key
  - `06-npm-install.sh` - Run `npm install`
  - `07-build-assets.sh` - Run `npm run build`
  - `08-run-migrations.sh` - Run Laravel migrations
  - `pre-rm.d/01-backup-database.sh` - Backup database before removal
  - `post-rm.d/01-herd-unsecure.sh` - Remove Herd SSL config
  - `post-rm.d/02-drop-database.sh` - Drop database (opt-in via `--drop-db`)
- **Repo-specific hooks** - Create subdirectories matching repo names (e.g., `post-add.d/myapp/`) for hooks that only run for specific repositories
- **Per-repository config** - Load `.wtconfig` from bare repo directory (e.g., `~/Herd/myapp.git/.wtconfig`) for repo-specific settings like `DEFAULT_BASE`
- **Hook control flags** - Skip specific hooks via environment variables: `WT_SKIP_DB`, `WT_SKIP_COMPOSER`, `WT_SKIP_NPM`, `WT_SKIP_BUILD`, `WT_SKIP_MIGRATE`, `WT_SKIP_HERD`
- **Installer merge/overwrite modes** - Run `./install.sh --merge` to add new example hooks without overwriting existing ones, or `--overwrite` to replace all hooks (backs up first)

### Fixed
- **Hooks not running** - Fixed zsh glob qualifier order bug where `*(.x)(N)` didn't match executable files. Corrected to `*(N.x)` (null glob must come first)
- **URL generation** - Fixed `url_for()` to include repository name, generating correct URLs like `https://myapp--feature-login.test` instead of just `https://feature-login.test`
- **Repo-specific config loading** - Fixed `DEFAULT_BASE` not being loaded from per-repo `.wtconfig` files

## [3.6.0] - 2025-12-24

### Security
- **Config file hardening** - Configuration files are now parsed as key-value pairs instead of sourced, preventing arbitrary code execution via malicious `.wtrc` files
- **Hook execution security** - Hooks are now verified to be owned by the current user and not world-writable before execution
- **Input validation hardening** - Added protection against absolute paths, git flag injection (branches starting with `-`), reserved git references (`HEAD`, `refs/`), and malformed paths

### Added
- **`wt health <repo>`** - New command to check repository health (stale worktrees, orphaned databases, missing .env files, branch mismatches)
- **`wt report <repo>`** - New command to generate markdown status report with worktree summary, status, and hook availability
- **`wt clone` branch argument** - Clone and create worktree for a specific branch in one command: `wt clone <url> [name] [branch]`
  - If branch exists on remote, creates worktree for it
  - If branch doesn't exist, creates new branch from staging/main/master
- **Additional lifecycle hooks** - Added `pre-add`, `pre-rm`, `post-pull`, and `post-sync` hooks alongside existing `post-add` and `post-rm`
  - Pre-hooks can abort operations by returning non-zero exit code
- Database names are now automatically truncated with a hash suffix if they exceed MySQL's 64-character limit
- Confirmation prompt before `wt fresh` runs `migrate:fresh` (use `-f` to skip)

### Fixed
- Explicitly fetch remote base branches when using `origin/...` to ensure the latest version is used
- Branches with slashes (e.g., `origin/proj-jl/rethink`) are now properly fetched before creating worktrees

## [3.4.0] - 2025-12-23

### Added
- `wt cleanup` command to remove orphaned Herd nginx configurations and certificates
- `wt unlock` command to safely remove stale git lock files
- Helper to clean individual Herd site configs when unsecuring sites

### Fixed
- Improved temporary directory handling with explicit paths for safer cleanup during parallel pulls
- Prevents nginx startup failures caused by stale Herd configuration files

## [3.3.1] - 2025-12-21

### Changed
- URLs now use just the feature name instead of repo--branch format
  - Example: `feature/sms-unsubscribe` becomes `sms-unsubscribe.test` (was `scooda--feature-sms-unsubscribe.test`)

### Added
- `WT_URL_SUBDOMAIN` config option for subdomain prefix (e.g., `WT_URL_SUBDOMAIN=api` gives `api.sms-unsubscribe.test`)
- `wt ls` now reads `APP_URL` from `.env` when available

### Documentation
- Added "Golden Rule" section explaining that each worktree is a permanent home for one branch
- Documented safe vs unsafe git operations within worktrees
- Added guidance on fixing accidental branch switches

## [3.3.0] - 2025-12-21

### Added
- Branch/directory mismatch detection in `wt ls` and `wt status`
  - Warns when a worktree's directory name doesn't match its checked-out branch
- Automatic remote tracking setup when creating new branches
  - New branches are pushed and set to track their own remote branch
- JSON output now includes `mismatch` field in `wt ls --json`

### Fixed
- Fixed branch tracking issue where new branches could track wrong remote
- Worktrees now created with `--no-track` to prevent inheriting base branch tracking

## [3.2.1] - 2025-12-21

### Fixed
- Minor bug fixes and stability improvements

## [3.2.0] - 2025-12-20

### Added
- Initial public release
- Core worktree management: `add`, `rm`, `ls`, `repos`
- Navigation commands: `cd`, `code`, `open`, `switch`
- Git operations: `pull`, `pull-all`, `sync`, `status`
- Laravel integration: `fresh`, `migrate`, `tinker`, `log`
- Maintenance: `clone`, `prune`, `exec`, `doctor`
- Automatic `.env` setup with unique `APP_URL` per worktree
- Automatic MySQL database creation per worktree
- Laravel Herd integration with HTTPS via `herd secure`
- fzf integration for interactive branch selection
- Tab completion for zsh
- JSON output mode for scripting
- Protected branch safety (staging, main, master require `-f` to remove)
- Database backup on worktree removal
- macOS desktop notifications for long operations
- Parallel execution for `pull-all`

### Features from 3.0.0 (pre-public development)
- New commands: `repos`, `doctor`, `fresh`, `switch`, `migrate`, `tinker`, `log`
- Parallel `pull-all` for concurrent worktree updates
- Auto-create staging worktree on `clone`
- `--drop-db` flag to drop database after backup
- `--no-backup` flag to skip database backup on removal
