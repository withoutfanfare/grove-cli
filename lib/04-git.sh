#!/usr/bin/env zsh
# 04-git.sh - Git operations and repository helpers

# Git result cache (cleared between commands)
typeset -gA _GROVE_GIT_CACHE
typeset -gA _GROVE_STATUS_CACHE
# The base ref the status cache's base_behind field was computed against, and
# whether it resolved. Helpers that take a base consult the cache only when
# asked about this same base.
typeset -g _GROVE_STATUS_BASE=""
typeset -g _GROVE_STATUS_BASE_OK=false

# Sentinel branch name for detached-HEAD worktrees (see iterate_worktrees).
# Consumers treat this as the "branch" so detached worktrees stay visible.
typeset -g GROVE_DETACHED_BRANCH="(detached)"

# Sentinel returned by ahead/behind helpers when the base ref cannot be resolved
# (not fetched / DEFAULT_BASE misconfigured). Distinguishes "unknown" from a
# genuine zero. JSON consumers should map "?" to null / "unknown".
typeset -g GROVE_UNKNOWN="?"

# Fetch cache configuration
GROVE_FETCH_CACHE_TTL="${GROVE_FETCH_CACHE_TTL:-30}"  # 30 seconds default
GROVE_FETCH_CACHE_DIR="${TMPDIR:-/tmp}/grove-fetch-cache"

# Get fetch cache file path for a repo + fetch-args combination
# Keying on the args (not just the repo) prevents one fetch scope's cache from
# satisfying a later fetch with different args.
_fetch_cache_file() {
  local git_dir="$1"; shift
  local hash="${git_dir:t}"  # Use basename for simplicity
  hash="${hash//[^a-zA-Z0-9_-]/_}"
  # Sanitise the fetch args into a filename-safe suffix
  local args_key="$*"
  args_key="${args_key//[^a-zA-Z0-9]/_}"
  print -r -- "$GROVE_FETCH_CACHE_DIR/${hash}${args_key:+__${args_key}}"
}

# Last computed fetch cache age (set by _fetch_cache_valid for reuse)
typeset -g _FETCH_CACHE_AGE=0

# Check if fetch cache is valid (not expired)
_fetch_cache_valid() {
  local cache_file="$1"
  [[ -f "$cache_file" ]] || return 1

  local cache_time now
  cache_time="$(file_mtime "$cache_file")" || return 1
  now="$(_get_now)"
  _FETCH_CACHE_AGE=$((now - cache_time))

  (( _FETCH_CACHE_AGE < GROVE_FETCH_CACHE_TTL ))
}

# cached_fetch — Run git fetch, skipping if recently fetched within TTL window
cached_fetch() {
  local git_dir="$1"
  shift
  local fetch_args=("$@")

  # Skip caching if TTL is 0
  # Fetch stderr is left visible (consistent with force_fetch) so transport/auth
  # failures surface instead of being silently swallowed.
  if (( GROVE_FETCH_CACHE_TTL <= 0 )); then
    git --git-dir="$git_dir" fetch "${fetch_args[@]}"
    return
  fi

  mkdir -p "$GROVE_FETCH_CACHE_DIR" 2>/dev/null

  local cache_file
  cache_file="$(_fetch_cache_file "$git_dir" "${fetch_args[@]}")"

  if _fetch_cache_valid "$cache_file"; then
    # Diagnostic only — never emit in JSON mode (would contaminate the data contract)
    [[ "$JSON_OUTPUT" == true ]] || dim "(using cached fetch, ${_FETCH_CACHE_AGE}s old)"
    return 0
  fi

  if git --git-dir="$git_dir" fetch "${fetch_args[@]}"; then
    touch "$cache_file"
    return 0
  fi
  return 1
}

# force_fetch — Run git fetch, bypassing the TTL cache
force_fetch() {
  local git_dir="$1"
  shift

  local cache_file
  cache_file="$(_fetch_cache_file "$git_dir" "$@")"
  rm -f "$cache_file" 2>/dev/null

  git --git-dir="$git_dir" fetch "$@"
}

# clear_fetch_cache — Remove all fetch cache files and recreate the directory
clear_fetch_cache() {
  rm -rf "$GROVE_FETCH_CACHE_DIR" 2>/dev/null
  mkdir -p "$GROVE_FETCH_CACHE_DIR" 2>/dev/null
}

# clear_git_cache — Reset in-memory git and status caches (call at command start)
clear_git_cache() {
  _GROVE_GIT_CACHE=()
  _GROVE_STATUS_CACHE=()
  _GROVE_STATUS_UNREADABLE=()
  _GROVE_STATUS_BASE=""
  _GROVE_STATUS_BASE_OK=false
}

# iterate_worktrees — Call a callback(path, branch) for each worktree in a repo
# Detached-HEAD worktrees have no `branch` porcelain line; they emit a `detached`
# marker instead. To keep them visible to every consumer (cmd_ls/branches/report),
# such worktrees are reported with the sentinel branch GROVE_DETACHED_BRANCH
# ("(detached)"). Callers that need to special-case them can match this sentinel.
iterate_worktrees() {
  local git_dir="$1" callback="$2"
  local wt_path="" wt_branch="" line=""

  local output=""
  output="$(git --git-dir="$git_dir" worktree list --porcelain 2>/dev/null)" || return 1

  while IFS= read -r line; do
    case "$line" in
      "worktree "*)
        wt_path="${line#worktree }"
        ;;
      "branch "*)
        wt_branch="${line#branch refs/heads/}"
        ;;
      "detached")
        wt_branch="$GROVE_DETACHED_BRANCH"
        ;;
      "")
        if [[ -n "$wt_path" && -n "$wt_branch" && "$wt_path" != *.git ]]; then
          "$callback" "$wt_path" "$wt_branch"
        fi
        wt_path=""
        wt_branch=""
        ;;
    esac
  done <<< "$output"

  # Handle last entry (if output doesn't end with blank line)
  if [[ -n "$wt_path" && -n "$wt_branch" && "$wt_path" != *.git ]]; then
    "$callback" "$wt_path" "$wt_branch"
  fi
}

# git_status_bounded — `git status` for a worktree, time-boxed
#
# Files offloaded to iCloud can stall `git status` for minutes. perl's alarm
# survives exec, so git is killed when it fires (macOS has no `timeout`).
# A worktree the status collection already failed on is refused at once, so
# the per-worktree fallbacks do not each wait out the limit again.
#
# Arguments:
#   $1  - worktree path
#   $2+ - arguments for `git status`
typeset -gA _GROVE_STATUS_UNREADABLE=()
git_status_bounded() {
  local wt_path="$1"; shift
  [[ -z "${_GROVE_STATUS_UNREADABLE[$wt_path]:-}" ]] || return 1
  local limit="${GROVE_STATUS_TIMEOUT:-10}"
  [[ "$limit" == <1-> ]] || limit=10   # alarm treats anything else as "no limit"
  # shortcut: no time limit when perl, timeout and gtimeout are all missing; refuse instead if such hosts start hanging
  local -a bound=()
  local tool
  if command -v perl >/dev/null 2>&1; then
    bound=(perl -e 'alarm shift; exec @ARGV or exit 127' "$limit")
  else
    for tool in timeout gtimeout; do
      command -v "$tool" >/dev/null 2>&1 || continue
      bound=("$tool" "$limit")
      break
    done
  fi
  # Size and modified time only: reading content would download every offloaded file.
  "${bound[@]}" git --no-optional-locks \
    -c core.checkStat=minimal -c core.trustctime=false -C "$wt_path" status "$@"
}

# _worktree_status_record — Gather one worktree's status in three git calls
#
# Arguments:
#   $1 - worktree path
#   $2 - base ref already verified to resolve, or "" when it does not
#
# Sets REPLY to "sha|dirty|ahead|behind|timestamp|changes|untracked|base_behind":
#   ahead/behind  - against the branch's upstream ("?" when it has none)
#   changes       - porcelain entries, untracked files included (so "dirty"
#                   agrees with `info`, `status` and the health score)
#   base_behind   - commits the base has that HEAD lacks ("?" if no base)
# Returns 1 when git cannot read the worktree.
_worktree_status_record() {
  local wt_path="$1" base="$2"
  local out
  out="$(git_status_bounded "$wt_path" --porcelain=v2 --branch 2>/dev/null)" || return 1

  # porcelain v2 headers carry the SHA and, only when an upstream is set and
  # resolves, "# branch.ab +A -B". No header means ahead/behind are unknown,
  # so a never-pushed branch never looks fully synced.
  local line ab sha="unknown" ahead="$GROVE_UNKNOWN" behind="$GROVE_UNKNOWN"
  local -i changes=0 untracked=0
  for line in "${(@f)out}"; do
    case "$line" in
      "# branch.oid "*)
        sha="${line#\# branch.oid }"
        [[ "$sha" == "(initial)" ]] && sha="unknown" || sha="${sha:0:7}"
        ;;
      "# branch.ab "*)
        ab="${line#\# branch.ab }"
        ahead="${${ab%% *}#+}"
        behind="${${ab##* }#-}"
        ;;
      "#"*|"") ;;
      "? "*) changes+=1; untracked+=1 ;;
      *) changes+=1 ;;
    esac
  done
  [[ "$ahead" == "$GROVE_UNKNOWN" || "$ahead" =~ ^[0-9]+$ ]] || ahead="$GROVE_UNKNOWN"
  [[ "$behind" == "$GROVE_UNKNOWN" || "$behind" =~ ^[0-9]+$ ]] || behind="$GROVE_UNKNOWN"

  local dirty=clean
  (( changes > 0 )) && dirty=dirty

  local timestamp
  timestamp="$(git -C "$wt_path" log -1 --format=%ct 2>/dev/null)" || timestamp=0
  [[ "$timestamp" =~ ^[0-9]+$ ]] || timestamp=0

  local base_behind="$GROVE_UNKNOWN"
  if [[ -n "$base" ]]; then
    base_behind="$(git -C "$wt_path" rev-list --count "HEAD..$base" 2>/dev/null)" || base_behind="$GROVE_UNKNOWN"
    [[ "$base_behind" =~ ^[0-9]+$ ]] || base_behind="$GROVE_UNKNOWN"
  fi

  REPLY="$sha|$dirty|$ahead|$behind|$timestamp|$changes|$untracked|$base_behind"
}

# collect_worktree_statuses — Gather status for all worktrees into the cache
#
# The per-worktree git calls run CONCURRENTLY (see parallel_collect). Walking
# them one at a time cost roughly 0.65s per worktree on a large repo, so this
# alone spent ~10s on a repo with fifteen worktrees before anything was printed
# — the dominant half of a `grove ls` that felt like a hang from the desktop app.
#
# Arguments:
#   $1 - git directory
#   $2 - base ref for base_behind (default: $DEFAULT_BASE); validated and
#        resolved once here, not once per worktree
collect_worktree_statuses() {
  local git_dir="$1"
  _GROVE_STATUS_CACHE=()
  _GROVE_STATUS_BASE="${2:-$DEFAULT_BASE}"
  _GROVE_STATUS_BASE_OK=false
  validate_git_ref "$_GROVE_STATUS_BASE" "base ref"
  if [[ -n "$_GROVE_STATUS_BASE" ]] &&
     git --git-dir="$git_dir" rev-parse --verify --quiet "$_GROVE_STATUS_BASE" >/dev/null 2>&1; then
    _GROVE_STATUS_BASE_OK=true
  fi
  local _cws_base=""
  [[ "$_GROVE_STATUS_BASE_OK" == true ]] && _cws_base="$_GROVE_STATUS_BASE"

  # Callback that gathers status for a single worktree.
  #
  # Sets REPLY rather than writing the cache directly: it runs in a subshell,
  # so an assignment to _GROVE_STATUS_CACHE here would be discarded on exit.
  # The parent does the cache write once every worker has reported.
  _collect_status_cb() {
    local wt_path="$1"
    REPLY=""
    # Verify the worktree has a .git reference (file or directory)
    [[ -d "$wt_path/.git" || -f "$wt_path/.git" ]] || return 0
    _worktree_status_record "$wt_path" "$_cws_base" || REPLY=""
  }

  # Gather the paths first — one cheap `git worktree list` — so the expensive
  # per-worktree work can be fanned out. Names are `_cws_`-prefixed: zsh scopes
  # `local` dynamically, so a plain name would be visible to the callback.
  local -a _cws_paths=()
  _collect_path_cb() { _cws_paths+=("$1") }
  iterate_worktrees "$git_dir" _collect_path_cb || return 1

  local -a _cws_values=()
  parallel_collect _collect_status_cb _cws_paths _cws_values

  # A worker that found no .git reference (or failed outright) reports an empty
  # string; leaving it out of the cache preserves the old behaviour exactly,
  # where such a worktree was never written and callers fall back to direct git.
  local _cws_i=0 _cws_path=""
  for _cws_path in "${_cws_paths[@]}"; do
    _cws_i=$(( _cws_i + 1 ))
    if [[ -n "${_cws_values[$_cws_i]}" ]]; then _GROVE_STATUS_CACHE[$_cws_path]="${_cws_values[$_cws_i]}"
    elif [[ -e "$_cws_path/.git" ]]; then
      _GROVE_STATUS_UNREADABLE[$_cws_path]=1
      [[ "$JSON_OUTPUT" == true ]] || warn "Could not read git status in $_cws_path within the limit; raise GROVE_STATUS_TIMEOUT or run 'git status' there once"
    fi
  done

  return 0
}

# get_cached_status — Retrieve a single status field from the worktree cache
#
# Fields: sha dirty ahead behind timestamp changes untracked base_behind all.
# Sets REPLY as well as printing, so hot paths can call it without a subshell.
get_cached_status() {
  local wt_path="$1"
  local field="$2"
  REPLY=""

  local cached="${_GROVE_STATUS_CACHE[$wt_path]:-}"
  [[ -z "$cached" ]] && return 1

  local -a f=("${(@s:|:)cached}")
  case "$field" in
    sha)         REPLY="${f[1]}" ;;
    dirty)       REPLY="${f[2]}" ;;
    ahead)       REPLY="${f[3]}" ;;
    behind)      REPLY="${f[4]}" ;;
    timestamp)   REPLY="${f[5]}" ;;
    changes)     REPLY="${f[6]:-0}" ;;
    untracked)   REPLY="${f[7]:-0}" ;;
    base_behind) REPLY="${f[8]:-$GROVE_UNKNOWN}" ;;
    all)         REPLY="$cached" ;;
    *)
      # Unknown field requested — signal the caller rather than silently returning
      # success with no output.
      warn "get_cached_status: unknown field '$field'"
      return 1
      ;;
  esac
  print -r -- "$REPLY"
}

# cached_base_behind — Set REPLY to the cached commits-behind count for a worktree
# against $2, when the cache holds it for that same base. Returns 1 otherwise.
cached_base_behind() {
  local wt_path="$1" base="$2"
  REPLY=""
  [[ -n "$base" && "$base" == "$_GROVE_STATUS_BASE" ]] || return 1
  get_cached_status "$wt_path" base_behind >/dev/null || return 1
}

# has_cached_status — Return 0 if worktree status cache has data for the given path
has_cached_status() {
  local wt_path="$1"
  [[ -n "${_GROVE_STATUS_CACHE[$wt_path]:-}" ]]
}

# ensure_bare_repo — Exit with REPO_NOT_FOUND error if bare repo directory is missing
ensure_bare_repo() {
  local git_dir="$1"
  [[ -d "$git_dir" ]] || error_exit "REPO_NOT_FOUND" "Bare repo not found at '$git_dir'" 3
}

# ensure_worktree_config — Create config.worktree with core.bare=false if extensions.worktreeConfig is enabled
ensure_worktree_config() {
  local git_dir="$1"
  local wt_path="$2"

  # Only needed when extensions.worktreeConfig is enabled
  local worktree_config
  worktree_config="$(git --git-dir="$git_dir" config --get extensions.worktreeConfig 2>/dev/null || true)"
  [[ "$worktree_config" == "true" ]] || return 0

  # Resolve the worktree metadata directory inside the bare repo
  local wt_name="${wt_path:t}"
  local wt_config_file="$git_dir/worktrees/$wt_name/config.worktree"

  # Don't overwrite if it already exists
  if [[ -f "$wt_config_file" ]]; then
    return 0
  fi

  # Create config.worktree with core.bare=false so git recognises the worktree
  printf '[core]\n\tbare = false\n' > "$wt_config_file"
  dim "  Created config.worktree for worktree extensions support"
}

# ensure_fetch_refspec — Add wildcard fetch refspec if missing from remote.origin.fetch
ensure_fetch_refspec() {
  local git_dir="$1"
  local has_wildcard=false

  git --git-dir="$git_dir" remote get-url origin >/dev/null 2>&1 || return 0

  # Check if wildcard refspec exists
  while IFS= read -r refspec; do
    if [[ "$refspec" == "+refs/heads/*:refs/remotes/origin/*" ]]; then
      has_wildcard=true
      break
    fi
  done < <(git --git-dir="$git_dir" config --get-all remote.origin.fetch 2>/dev/null)

  if [[ "$has_wildcard" == false ]]; then
    dim "  Fixing fetch refspec to include all branches..."
    if ! git --git-dir="$git_dir" config --add remote.origin.fetch "+refs/heads/*:refs/remotes/origin/*"; then
      warn "Failed to add fetch refspec to remote.origin.fetch"
      return 1
    fi
  fi
}

# remote_branch_exists — Return 0 if branch exists on the remote origin
remote_branch_exists() {
  local git_dir="$1"
  local branch="$2"

  # Strip origin/ prefix if present
  branch="${branch#origin/}"

  # Validate branch name for security
  validate_git_ref "$branch" "branch"

  # Use ls-remote to check directly on remote (most reliable). Use PATH-resolved
  # git/ssh so this works under Homebrew/Apple-Silicon/nix, not just /usr/bin.
  # Match the EXACT ref with awk — grep's unanchored regex (`.` matches any char)
  # gives false positives for branches that are prefixes/regex-supersets of others.
  git --git-dir="$git_dir" ls-remote --heads origin "$branch" 2>/dev/null \
    | awk -v b="$branch" '$2 == "refs/heads/" b { found = 1 } END { exit !found }'
}

# list_repos — Print all repository names found in HERD_ROOT (one per line)
list_repos() {
  for dir in "$HERD_ROOT"/*.git(N); do
    [[ -d "$dir" ]] && print -r -- "${${dir:t}%.git}"
  done
}

# list_worktree_branches — Print active worktree branch names for a repo (one per line)
list_worktree_branches() {
  local repo="$1"
  local git_dir; git_dir="$(git_dir_for "$repo")"
  [[ -d "$git_dir" ]] || return 0

  # Callback that prints just the branch name
  _list_branches_cb() { print -r -- "$2"; }

  iterate_worktrees "$git_dir" _list_branches_cb
}

# select_branch_fzf — Interactively select a worktree branch using fzf
select_branch_fzf() {
  local repo="$1" prompt_text="${2:-Select branch}"
  local git_dir; git_dir="$(git_dir_for "$repo")"

  if ! command -v fzf >/dev/null 2>&1; then
    die "fzf not installed. Install with: brew install fzf"
  fi

  local branches; branches="$(list_worktree_branches "$repo")"
  [[ -n "$branches" ]] || die "No worktrees found for $repo"

  print -r -- "$branches" | fzf --prompt="$prompt_text: " --height=40% --reverse
}

# select_repo_fzf — Interactively select a repository using fzf
select_repo_fzf() {
  local prompt_text="${1:-Select repository}"

  if ! command -v fzf >/dev/null 2>&1; then
    die "fzf not installed. Install with: brew install fzf"
  fi

  local repos; repos="$(list_repos)"
  [[ -n "$repos" ]] || die "No repositories found in $HERD_ROOT"

  print -r -- "$repos" | fzf --prompt="$prompt_text: " --height=40% --reverse
}

# get_ahead_behind — Print "ahead behind" commit counts relative to a base ref
# When the base ref cannot be resolved (not fetched / misconfigured), prints the
# unknown sentinel "$GROVE_UNKNOWN $GROVE_UNKNOWN" (e.g. "? ?") rather than "0 0",
# so a wildly-stale worktree is not mistaken for level. JSON consumers should map
# "?" to null/"unknown".
get_ahead_behind() {
  local wt_path="$1" base="${2:-origin/staging}"
  local ahead behind

  # Validate base ref for security
  validate_git_ref "$base" "base ref"

  if ! git -C "$wt_path" rev-parse --verify "$base" >/dev/null 2>&1; then
    print -r -- "$GROVE_UNKNOWN $GROVE_UNKNOWN"
    return 0
  fi

  local counts; counts="$(git -C "$wt_path" rev-list --left-right --count HEAD..."$base" 2>/dev/null)" || counts="$GROVE_UNKNOWN"
  ahead="${counts%%	*}"
  behind="${counts##*	}"

  # Coerce to integers; malformed rev-list output falls back to 0
  [[ "$ahead" =~ ^[0-9]+$ ]] || ahead="$GROVE_UNKNOWN"
  [[ "$behind" =~ ^[0-9]+$ ]] || behind="$GROVE_UNKNOWN"

  print -r -- "$ahead $behind"
}

# worktree_base_sidecar_path — Absolute path of a worktree's own grove-base file
#
# `git rev-parse --git-path` resolves to the per-worktree administrative
# directory, which is the whole point: `git config --local` resolves from the
# COMMON config on a bare-repository layout, so every linked worktree saw the
# same grove.base and a worktree's real base was silently replaced by whichever
# one was written last. The result is absolute inside a linked worktree and
# relative to the worktree in a main checkout, so relative paths are joined.
#
# Prints nothing and returns 1 when the path is not inside a git worktree.
worktree_base_sidecar_path() {
  local wt_path="$1"
  local raw=""

  raw="$(git -C "$wt_path" rev-parse --git-path grove-base 2>/dev/null || true)"
  [[ -n "$raw" ]] || return 1

  if [[ "$raw" == /* ]]; then
    print -r -- "$raw"
  else
    print -r -- "$wt_path/$raw"
  fi
}

# worktree_base_for — Read a worktree's base ref, with fallback
#
# Resolution order:
#   1. the per-worktree grove-base sidecar (authoritative);
#   2. the supplied fallback, else DEFAULT_BASE. Legacy grove.base is shared
#      between linked worktrees and cannot identify any one worktree's base.
worktree_base_for() {
  local wt_path="$1"
  local fallback="${2:-$DEFAULT_BASE}"

  local base="" sidecar=""
  sidecar="$(worktree_base_sidecar_path "$wt_path" 2>/dev/null || true)"
  if [[ -n "$sidecar" && -r "$sidecar" ]]; then
    # An empty or whitespace-only sidecar falls through rather than returning
    # nothing, so a truncated write cannot silently blank the base.
    base="$(tr -d '[:space:]' < "$sidecar" 2>/dev/null || true)"
  fi

  [[ -n "$base" ]] || base="$fallback"

  print -r -- "$base"
}

# set_worktree_base — Save a worktree's base ref in its own sidecar
#
# Writes only the per-worktree sidecar. The common repository config cannot
# safely carry a worktree-specific value, even for older binaries.
set_worktree_base() {
  local wt_path="$1"
  local base="$2"

  [[ -n "$base" ]] || return 0

  # Validate base ref for security
  validate_git_ref "$base" "base ref"

  local sidecar=""
  sidecar="$(worktree_base_sidecar_path "$wt_path" 2>/dev/null || true)"
  if [[ -n "$sidecar" ]]; then
    # Write-then-rename so a reader never sees a half-written base.
    local tmp="${sidecar}.tmp.$$"
    if print -r -- "$base" > "$tmp" 2>/dev/null && mv -f "$tmp" "$sidecar" 2>/dev/null; then
      :
    else
      rm -f "$tmp" 2>/dev/null || true
      warn "Failed to save base ref '$base' for $wt_path (will fall back to default)"
    fi
  fi

  return 0
}

# get_last_commit_age — Return human-readable age of latest commit (e.g. "3d", "2w")
get_last_commit_age() {
  local wt_path="$1"
  local now epoch_seconds age_seconds age_days

  now="$(_get_now)"
  if get_cached_status "$wt_path" timestamp >/dev/null && [[ "$REPLY" =~ ^[1-9][0-9]*$ ]]; then
    epoch_seconds="$REPLY"
  else
    epoch_seconds="$(git -C "$wt_path" log -1 --format=%ct 2>/dev/null)" || { print -r -- "?"; return 0; }
  fi

  # Handle future timestamps (clock skew, timezone issues)
  if (( epoch_seconds > now )); then
    print -r -- "<1h"
    return 0
  fi

  age_seconds=$(( now - epoch_seconds ))

  # Bounds check to prevent overflow (max ~68 years for safety)
  # If age exceeds 2^31 seconds (~68 years), cap it
  if (( age_seconds > 2147483647 )); then
    print -r -- ">68y"
    return 0
  fi

  age_days=$(( age_seconds / 86400 ))

  # Additional sanity check on days (max 100 years)
  if (( age_days > 36500 )); then
    print -r -- ">100y"
    return 0
  fi

  if (( age_days == 0 )); then
    local hours=$(( age_seconds / 3600 ))
    if (( hours == 0 )); then
      print -r -- "<1h"
    else
      print -r -- "${hours}h"
    fi
  elif (( age_days < 7 )); then
    print -r -- "${age_days}d"
  elif (( age_days < 30 )); then
    print -r -- "$(( age_days / 7 ))w"
  elif (( age_days < 365 )); then
    print -r -- "$(( age_days / 30 ))mo"
  else
    print -r -- "$(( age_days / 365 ))y"
  fi
}

# get_commit_age_days — Return age of latest commit in integer days (capped at 36500)
get_commit_age_days() {
  local wt_path="$1"
  local now epoch_seconds age_seconds

  now="$(_get_now)"
  if get_cached_status "$wt_path" timestamp >/dev/null && [[ "$REPLY" =~ ^[1-9][0-9]*$ ]]; then
    epoch_seconds="$REPLY"
  else
    epoch_seconds="$(git -C "$wt_path" log -1 --format=%ct 2>/dev/null)" || { print -r -- "0"; return 0; }
  fi

  # Handle future timestamps (clock skew, timezone issues)
  if (( epoch_seconds > now )); then
    print -r -- "0"
    return 0
  fi

  age_seconds=$(( now - epoch_seconds ))

  # Bounds check to prevent overflow (max 100 years = 36500 days)
  local age_days=$(( age_seconds / 86400 ))
  if (( age_days > 36500 )); then
    print -r -- "36500"  # Cap at 100 years
    return 0
  fi

  print -r -- "$age_days"
}

# is_branch_merged — Return 0 if worktree HEAD is an ancestor of the base ref
# Returns 2 (distinct from "not merged" = 1) when the base ref cannot be resolved,
# so callers can tell "unknown" from a confident "not merged".
is_branch_merged() {
  local wt_path="$1" base="${2:-origin/staging}"

  # Validate base ref for security
  validate_git_ref "$base" "base ref"

  # Guard: if the base ref is unresolved (not fetched / misconfigured) we cannot
  # determine merge status — signal "unknown" rather than a false "not merged".
  # The status cache already resolved its base once; reuse that answer.
  if [[ -n "$_GROVE_STATUS_BASE" && "$base" == "$_GROVE_STATUS_BASE" ]]; then
    [[ "$_GROVE_STATUS_BASE_OK" == true ]] || return 2
  elif ! git -C "$wt_path" rev-parse --verify "$base" >/dev/null 2>&1; then
    return 2
  fi

  # Check if the base branch contains this commit
  if git -C "$wt_path" merge-base --is-ancestor HEAD "$base" 2>/dev/null; then
    return 0
  else
    local result=$?
    (( result == 1 )) && return 1
    return 2
  fi
}

# Include nested source edits without walking ignored build or dependency directories.
worktree_activity_time() {
  local root="$1" newest file
  local -a stamp files
  newest="$(file_mtime "$root")" || return 1
  zmodload zsh/stat || return 1
  files=("${(@0)$(git -C "$root" ls-files --cached --others --exclude-standard -z)}") || return 1
  for file in "${files[@]}"; do
    [[ -n "$file" ]] || continue
    zstat -L -A stamp +mtime -- "$root/$file" 2>/dev/null || continue
    (( stamp[1] > newest )) && newest=$stamp[1]
  done
  print -r -- "$newest"
}

# get_last_accessed_iso — Return filesystem mtime as ISO 8601 timestamp
get_last_accessed_iso() {
  local wt_path="$1"
  local mtime

  mtime="$(worktree_activity_time "$wt_path")" || mtime=""

  if [[ -z "$mtime" || ! "$mtime" =~ ^[0-9]+$ ]]; then
    print -r -- ""
    return 0
  fi

  # Convert epoch to ISO 8601 using OS-specific date format
  local iso_date
  case "$GROVE_OS" in
    Darwin)
      iso_date="$(date -r "$mtime" -u '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null)" || iso_date=""
      ;;
    *)
      iso_date="$(date -d "@$mtime" -u '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null)" || iso_date=""
      ;;
  esac

  print -r -- "$iso_date"
}

# get_commits_behind — Return number of commits HEAD is behind a base ref
# When the base ref cannot be resolved, prints the unknown sentinel "$GROVE_UNKNOWN"
# (e.g. "?") rather than "0", so callers can distinguish "unknown" from "level".
get_commits_behind() {
  local wt_path="$1" base="${2:-origin/staging}"
  local behind

  # Validate base ref for security
  validate_git_ref "$base" "base ref"

  # Reuse the status cache when it was built against this same base.
  if cached_base_behind "$wt_path" "$base"; then
    print -r -- "$REPLY"
    return 0
  fi

  if ! git -C "$wt_path" rev-parse --verify "$base" >/dev/null 2>&1; then
    print -r -- "$GROVE_UNKNOWN"
    return 0
  fi

  behind="$(git -C "$wt_path" rev-list --count HEAD.."$base" 2>/dev/null)" || behind="$GROVE_UNKNOWN"

  # Coerce to integer before arithmetic/JSON use
  [[ "$behind" =~ ^[0-9]+$ ]] || behind="$GROVE_UNKNOWN"

  print -r -- "$behind"
}

# is_branch_stale — Print "true" if branch is more than threshold commits behind base
is_branch_stale() {
  local wt_path="$1" base="${2:-origin/staging}" threshold="${3:-$GROVE_STALE_THRESHOLD}"
  local behind

  behind="$(get_commits_behind "$wt_path" "$base")"

  # Failed comparisons remain unknown rather than becoming a healthy result.
  if [[ ! "$behind" =~ ^[0-9]+$ ]]; then
    print -r -- "null"
    return 0
  fi

  if (( behind > threshold )); then
    print -r -- "true"
  else
    print -r -- "false"
  fi
}

# collect_worktrees — Populate a named array with "path|branch" entries for all worktrees
collect_worktrees() {
  local git_dir="$1"
  local _cw_target="$2"

  # Validate target is a safe variable name (alphanumeric and underscores only)
  if [[ ! "$_cw_target" =~ ^[a-zA-Z_][a-zA-Z0-9_]*$ ]]; then
    warn "collect_worktrees: invalid target variable name: '$_cw_target'"
    return 1
  fi

  eval "${_cw_target}=()"

  # Callback that appends "path|branch" to the target array
  _collect_wt_cb() { eval "${_cw_target}+=(\"\$1|\$2\")"; }

  iterate_worktrees "$git_dir" _collect_wt_cb
}

# check_worktree_mismatches — Warn about worktrees whose dir names don't match branch slugs.
# Exposes the mismatch count via the global GROVE_MISMATCH_COUNT (the exit status
# is reserved for success/failure, not overloaded as a count).
check_worktree_mismatches() {
  local git_dir="$1"
  # Derive repo name from git_dir (strip trailing .git and get basename)
  local repo="${${git_dir:t}%.git}"
  local mismatch_count=0
  local _cwm_worktrees=()
  collect_worktrees "$git_dir" _cwm_worktrees

  local wt_entry wt_path branch match_result expected_slug
  for wt_entry in "${_cwm_worktrees[@]}"; do
    wt_path="${wt_entry%%|*}"
    branch="${wt_entry##*|}"

    match_result="$(check_branch_directory_match "$wt_path" "$branch" "$repo")"
    if [[ "$match_result" == mismatch\|* ]]; then
      expected_slug="${match_result#mismatch|}"
      if [[ $mismatch_count -eq 0 ]]; then
        warn "Branch/directory mismatches found:"
      fi
      print -r -- "  ${C_YELLOW}!${C_RESET} ${wt_path:t} (branch: $branch, expected dir slug: $expected_slug)"
      mismatch_count=$((mismatch_count + 1))
    fi
  done

  typeset -g GROVE_MISMATCH_COUNT=$mismatch_count
  return 0
}
