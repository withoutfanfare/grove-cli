#!/usr/bin/env zsh
# git-ops.sh - Git operation commands

# cmd_fetch — Refresh a repository's remote-tracking refs, touching no worktree
#
# Fetching is already a step inside `pull`, `sync` and `status`, but there was
# no way to ask for JUST it. The Grove desktop app wants exactly that: it
# refreshes every repository on a timer so ahead/behind counts stay honest
# between manual actions, and it must not check anything out to do it. It had
# been calling `grove fetch` all along, against a command that did not exist —
# every call failed, and the counts silently went stale.
#
# Read-only by design: `--all --prune --quiet` updates remote refs and drops
# refs for branches deleted upstream. No working tree is touched, nothing is
# merged or rebased, so this is safe to run on a timer against a repo somebody
# is actively working in.
#
# Goes through cached_fetch, so GROVE_FETCH_CACHE_TTL still collapses a burst
# of calls into one network round trip; `--no-cache` or `--refresh` forces it.
cmd_fetch() {
  local repo="${1:-}"

  # Auto-detect from the current directory, matching pull/sync — running
  # `grove fetch` inside a worktree should mean "this repo".
  if [[ -z "$repo" ]] && detect_current_worktree --allow-detached; then
    repo="$DETECTED_REPO"
    [[ "$JSON_OUTPUT" == true ]] || dim "  Detected: $repo"
  fi

  [[ -n "$repo" ]] || error_exit "INVALID_INPUT" "Usage: grove fetch [<repo>] - Run from within a worktree to auto-detect, or name the repository." 2

  validate_name "$repo" "repository"

  local git_dir; git_dir="$(git_dir_for "$repo")"
  ensure_bare_repo "$git_dir"

  # A fetch that fails is reported as a failure. Unlike pull and sync — which
  # warn and carry on against local refs because they still have useful work to
  # do — refreshing refs IS the whole job here, so a caller polling on a timer
  # must be able to tell a real refresh from a silent no-op.
  if ! cached_fetch "$git_dir" --all --prune --quiet; then
    error_exit "GIT_ERROR" "Failed to fetch $repo. Check the remote is reachable." 1
  fi

  [[ "$JSON_OUTPUT" == true ]] || ok "Fetched $repo"
  return 0
}

# Only unwind a rebase started by this pull. A pre-existing rebase belongs to the user.
_pull_rebase() {
  local wt="$1" admin rc
  shift
  admin="$(git -C "$wt" rev-parse --absolute-git-dir)" || return 1
  if [[ -d "$admin/rebase-merge" || -d "$admin/rebase-apply" ]]; then
    print -r -- "A rebase is already in progress" >&2
    return 1
  fi
  LC_ALL=C git -C "$wt" "$@" && return 0
  rc=$?
  if [[ -d "$admin/rebase-merge" || -d "$admin/rebase-apply" ]]; then
    git -C "$wt" rebase --abort || print -r -- "Could not abort the failed rebase" >&2
  fi
  return $rc
}

# cmd_pull — Pull latest changes for a single worktree with rebase
cmd_pull() {
  local repo="${1:-}"; local branch="${2:-}"

  # Auto-detect from current directory if no args
  if [[ -z "$repo" ]] && detect_current_worktree; then
    repo="$DETECTED_REPO"
    branch="$DETECTED_BRANCH"
    dim "  Detected: $repo / $branch"
  fi

  # Handle fzf selection if branch not provided
  if [[ -n "$repo" && -z "$branch" ]] && command -v fzf >/dev/null 2>&1; then
    validate_name "$repo" "repository"
    branch="$(select_branch_fzf "$repo" "Select worktree to pull")" || error_exit "INVALID_INPUT" "no branch selected" 2
    validate_name "$branch" "branch"
  fi

  [[ -n "$repo" && -n "$branch" ]] || error_exit "INVALID_INPUT" "Usage: grove pull [<repo> [<branch>]] - Run from within a worktree to auto-detect, or specify repo/branch." 2

  validate_name "$repo" "repository"
  validate_name "$branch" "branch"

  local git_dir; git_dir="$(git_dir_for "$repo")"
  local wt_path; wt_path="$(resolve_worktree_path "$repo" "$branch")" ||
    error_exit "WORKTREE_NOT_FOUND" "no matching worktree registered for '$repo' branch '$branch'" 3

  ensure_bare_repo "$git_dir"
  [[ -d "$wt_path" ]] || die_wt_not_found "$repo" "$wt_path"

  load_repo_config "$git_dir"
  local app_url; app_url="$(worktree_url "$repo" "$branch" "$wt_path")"
  # Unknown is fine here: an agent worktree may have no database of its own.
  # The name only feeds post-pull hooks, which skip_hooks_without_database guards.
  local db_name; db_name="$(db_name_for "$repo" "$branch" "$wt_path")" || db_name=""

  # Capture pull output and exit code for JSON support
  local pull_output pull_exit_code=0 before_sha=""
  if [[ "$JSON_OUTPUT" == true ]]; then
    before_sha="$(git -C "$wt_path" rev-parse --verify HEAD)" || return 4
  fi
  [[ "$JSON_OUTPUT" != true ]] && info "Pulling latest changes in ${C_MAGENTA}$branch${C_RESET}..."
  pull_output="$(_pull_rebase "$wt_path" pull --rebase 2>&1)" || pull_exit_code=$?

  if [[ "$JSON_OUTPUT" == true ]]; then
    local already_up_to_date=false conflicts=false commits_pulled=0

    if (( pull_exit_code == 0 )); then
      [[ "$before_sha" == "$(git -C "$wt_path" rev-parse HEAD)" ]] && already_up_to_date=true
      commits_pulled="$(git -C "$wt_path" rev-list --count "$before_sha..@{upstream}" 2>/dev/null)" || commits_pulled=0
    elif [[ "$pull_output" == *"CONFLICT"* ]]; then
      conflicts=true
    fi

    local success_bool; [[ $pull_exit_code -eq 0 ]] && success_bool="true" || success_bool="false"
    json_escape "$pull_output"; local _je_msg="$REPLY"
    format_json "{\"success\": $success_bool, \"already_up_to_date\": $already_up_to_date, \"conflicts\": $conflicts, \"commits_pulled\": $commits_pulled, \"message\": \"$_je_msg\"}"

    # Run post-pull hooks even for JSON output (only on success)
    if (( pull_exit_code == 0 )); then
      skip_hooks_without_database "post-pull" "$repo" "$branch" "$db_name" ||
        run_hooks "post-pull" "$repo" "$branch" "$wt_path" "$app_url" "$db_name" >/dev/null 2>&1
    fi
    # Normalise the failure exit to grove's curated GIT_ERROR code (4) so JSON and text
    # modes agree; raw git status (often 1) is meaningless to callers. Keep 0 on success.
    (( pull_exit_code == 0 )) && return 0
    return 4
  fi

  # Text output mode
  if (( pull_exit_code != 0 )); then
    print -r -- "$pull_output"
    error_exit "GIT_ERROR" "pull failed" 4
  fi
  print -r -- "$pull_output"
  ok "Pull complete"

  # Run post-pull hooks
  skip_hooks_without_database "post-pull" "$repo" "$branch" "$db_name" ||
    run_hooks "post-pull" "$repo" "$branch" "$wt_path" "$app_url" "$db_name"
}

# cmd_pull_all — Pull latest changes for all worktrees in a repository in parallel
cmd_pull_all() {
  local repo="${1:-}"

  # Multi-repo mode (not supported with JSON)
  if [[ "${ALL_REPOS:-false}" == true || -z "$repo" ]]; then
    [[ "$JSON_OUTPUT" == true ]] && error_exit "INVALID_INPUT" "JSON output not supported with --all-repos" 2

    if [[ "${ALL_REPOS:-false}" == true ]]; then
      info "Pulling all worktrees across all repositories..."
      print -r -- ""
    else
      [[ -n "$repo" ]] || error_exit "INVALID_INPUT" "Usage: grove pull-all <repo> - Use --all-repos to pull across all repositories." 2
    fi

    local total_success=0 total_failed=0
    for git_dir in "$HERD_ROOT"/*.git(N); do
      [[ -d "$git_dir" ]] || continue
      local repo_name="${${git_dir:t}%.git}"
      print -r -- "${C_BOLD}${C_CYAN}$repo_name${C_RESET}"
      _pull_all_for_repo "$repo_name" "$git_dir"
      print -r -- ""
    done

    ok "Pull complete across all repositories"
    return 0
  fi

  validate_name "$repo" "repository"

  local git_dir
  git_dir="$(git_dir_for "$repo")"
  ensure_bare_repo "$git_dir"

  _pull_all_for_repo "$repo" "$git_dir"
}

_pull_all_for_repo() {
  local repo="$1"
  local git_dir="$2"

  [[ "$JSON_OUTPUT" != true ]] && dim "  Fetching latest..."
  # The jobs below only rebase onto what this fetch brought in. If it fails,
  # rebasing onto stale remote-tracking refs would report "up to date" for a
  # pull that never happened, so every worktree is reported as failed instead.
  local fetch_error=""
  if ! fetch_error="$(git --git-dir="$git_dir" fetch --all --prune --quiet 2>&1)"; then
    fetch_error="Fetch failed, nothing was pulled: ${fetch_error:-git fetch exited with an error}"
  else
    fetch_error=""
  fi

  # Collect worktrees using shared helper
  local worktrees=()
  collect_worktrees "$git_dir" worktrees

  if (( ${#worktrees[@]} == 0 )); then
    if [[ "$JSON_OUTPUT" == true ]]; then
      json_escape "$repo"; local _je_repo="$REPLY"
      format_json "{\"repo\":\"$_je_repo\",\"worktrees\":[],\"summary\":{\"total\":0,\"succeeded\":0,\"failed\":0,\"up_to_date\":0}}"
      return 0
    fi
    dim "No worktrees found."
    return 0
  fi

  # Pull each worktree in parallel
  local total=${#worktrees[@]}
  local count=0 failed=0 up_to_date=0

  [[ "$JSON_OUTPUT" != true ]] && info "Pulling $total worktree(s) in parallel..."

  # Create temp directory for results
  local tmpdir; tmpdir="$(mktemp -d)"
  [[ -n "$tmpdir" && -d "$tmpdir" ]] || { warn "Could not create temp directory for parallel pull"; return 1; }
  trap "rm -rf '$tmpdir'" EXIT

  # Launch parallel pulls, at most GROVE_MAX_PARALLEL at a time. The repo was
  # fetched once above and every worktree shares its remote-tracking refs, so
  # each job only rebases onto its upstream: a per-worktree `git pull` fetched
  # from the network again, N times, with N concurrent writers to the same refs.
  local pids=()
  local idx=0
  local max_jobs="${GROVE_MAX_PARALLEL:-4}"
  [[ "$max_jobs" =~ ^[1-9][0-9]*$ ]] || max_jobs=4
  local wt_path wt_branch
  for wt_entry in "${worktrees[@]}"; do
    wt_path="${wt_entry%%$'\0'*}"
    wt_branch="${wt_entry#*$'\0'}"

    # Sliding window: before starting job idx, wait for job idx - max_jobs.
    (( idx >= max_jobs )) && { wait "${pids[idx - max_jobs + 1]}" 2>/dev/null || true; }

    (
      local pull_output pull_exit_code=0
      local result_status="ok"
      local already_up_to_date=false
      local commits_pulled=0
      local before_sha after_sha

      before_sha="$(git -C "$wt_path" rev-parse HEAD 2>/dev/null)" || before_sha=""
      if [[ -n "$fetch_error" ]]; then
        pull_output="$fetch_error"
        pull_exit_code=1
      elif ! git -C "$wt_path" rev-parse --verify --quiet '@{upstream}' >/dev/null 2>&1; then
        pull_output="There is no tracking information for the current branch."
        pull_exit_code=1
      else
        # Upstream commits HEAD lacks: what this pull brings in.
        commits_pulled="$(git -C "$wt_path" rev-list --count 'HEAD..@{upstream}' 2>/dev/null)" || commits_pulled=0
        # No upstream argument: rebase then uses the configured upstream with
        # --fork-point, as `git pull --rebase` does.
        pull_output="$(_pull_rebase "$wt_path" rebase 2>&1)" || pull_exit_code=$?
        # Drop rebase's progress redraws (CR and "erase line" escapes).
        pull_output="${pull_output//$'\e'\[K/}"
        pull_output="${pull_output//$'\r'/}"
      fi
      after_sha="$(git -C "$wt_path" rev-parse HEAD 2>/dev/null)" || after_sha=""
      [[ "$commits_pulled" =~ ^[0-9]+$ ]] || commits_pulled=0

      if (( pull_exit_code != 0 )); then
        result_status="fail"
        commits_pulled=0
      elif [[ "$before_sha" == "$after_sha" ]]; then
        already_up_to_date=true
        commits_pulled=0
      fi

      # Write the structural fields as a JSON line for later parsing. The message is
      # written SEPARATELY, already json_escape'd, to "$tmpdir/$idx.msg" and read back
      # verbatim by the parent — never re-parsed-then-re-embedded (a round-trip drops
      # the escaping and produces malformed JSON for output with quotes/backslashes/newlines).
      json_escape "$pull_output"
      print -rn -- "$REPLY" > "$tmpdir/$idx.msg"
      print -r -- "{\"status\":\"$result_status\",\"already_up_to_date\":$already_up_to_date,\"commits_pulled\":$commits_pulled}" > "$tmpdir/$idx"
    ) &
    pids+=($!)
    idx=$((idx + 1))
  done

  # Wait for all to complete
  for pid in "${pids[@]}"; do
    wait "$pid" 2>/dev/null || true
  done

  # JSON output mode - collect results into JSON array
  if [[ "$JSON_OUTPUT" == true ]]; then
    local worktree_results=()
    # Declare loop variables outside the loop to avoid zsh re-declaration issues.
    # NB: wt_branch is ALREADY local from the launch loop above — re-`local`-ing a
    # variable that holds a value makes zsh echo "wt_branch=..." to stdout, which would
    # corrupt the JSON. Reuse it; only declare the genuinely new locals here.
    local result_data result_status already_up commits msg success _je_branch
    idx=0
    for wt_entry in "${worktrees[@]}"; do
      wt_branch="${wt_entry#*$'\0'}"
      json_escape "$wt_branch"; _je_branch="$REPLY"
      if [[ ! -f "$tmpdir/$idx" ]]; then
        # No result file: the job died before recording its outcome. Emit an explicit
        # failed entry rather than dropping it, so total == succeeded + failed always holds.
        failed=$((failed + 1))
        worktree_results+=("{\"branch\":\"$_je_branch\",\"success\":false,\"already_up_to_date\":false,\"commits_pulled\":0,\"message\":\"no result recorded\"}")
        idx=$((idx + 1))
        continue
      fi

      result_data="$(cat "$tmpdir/$idx")"
      # Parse the structural fields using pure Zsh (zero subprocess spawns)
      result_status="$(json_get_string "$result_data" "status")"
      already_up="$(json_get_value "$result_data" "already_up_to_date")"
      commits="$(json_get_value "$result_data" "commits_pulled")"
      # Read the already-escaped message verbatim from its own file — never re-parse
      # and re-embed (that round-trip drops the escaping and corrupts the JSON).
      msg=""
      [[ -f "$tmpdir/$idx.msg" ]] && msg="$(cat "$tmpdir/$idx.msg")"

      # Provide defaults for potentially empty values to ensure valid JSON
      [[ -z "$already_up" ]] && already_up="false"
      [[ -z "$commits" ]] && commits="0"

      success=true
      [[ "$result_status" == "fail" ]] && success=false
      [[ "$result_status" == "ok" ]] && count=$((count + 1))
      [[ "$result_status" == "fail" ]] && failed=$((failed + 1))
      [[ "$already_up" == "true" ]] && up_to_date=$((up_to_date + 1))

      worktree_results+=("{\"branch\":\"$_je_branch\",\"success\":$success,\"already_up_to_date\":$already_up,\"commits_pulled\":$commits,\"message\":\"$msg\"}")
      idx=$((idx + 1))
    done

    rm -rf "$tmpdir"
    trap - EXIT

    json_escape "$repo"; local _je_repo2="$REPLY"
    format_json "{\
\"repo\":\"$_je_repo2\",\
\"worktrees\":[${(j:,:)worktree_results}],\
\"summary\":{\"total\":$total,\"succeeded\":$count,\"failed\":$failed,\"up_to_date\":$up_to_date}\
}"
    return 0
  fi

  # Text output mode - collect results
  # Declare loop variables outside the loop to avoid zsh re-declaration output.
  # wt_branch is already local from the launch loop above; re-`local`-ing it (it holds
  # a value) would echo "wt_branch=..." to stdout, so only declare the new locals.
  local result_data result_status
  idx=0
  for wt_entry in "${worktrees[@]}"; do
    wt_branch="${wt_entry#*$'\0'}"
    if [[ -f "$tmpdir/$idx" ]]; then
      result_data="$(cat "$tmpdir/$idx")"
      # Parse JSON using pure Zsh (zero subprocess spawns)
      result_status="$(json_get_string "$result_data" "status")"
      if [[ "$result_status" == "ok" ]]; then
        ok "  $wt_branch"
        count=$((count + 1))
      else
        warn "  $wt_branch - failed"
        failed=$((failed + 1))
      fi
    fi
    idx=$((idx + 1))
  done

  rm -rf "$tmpdir"
  trap - EXIT

  print -r -- ""
  ok "Pulled $count worktree(s)"
  (( failed > 0 )) && warn "$failed worktree(s) had issues"

  # Send notification
  if (( failed > 0 )); then
    notify "grove pull-all" "Completed: $count success, $failed failed"
  else
    notify "grove pull-all" "All $count worktrees updated"
  fi
}

# cmd_sync — Rebase a worktree onto a base branch
cmd_sync() {
  local repo="${1:-}"; local branch="${2:-}"; local base="${3:-}"

  # Auto-detect from current directory if no args
  if [[ -z "$repo" ]] && detect_current_worktree; then
    repo="$DETECTED_REPO"
    branch="$DETECTED_BRANCH"
    dim "  Detected: $repo / $branch"
  fi

  # Handle fzf selection if branch not provided
  if [[ -n "$repo" && -z "$branch" ]] && command -v fzf >/dev/null 2>&1; then
    validate_name "$repo" "repository"
    branch="$(select_branch_fzf "$repo" "Select worktree to sync")" || error_exit "INVALID_INPUT" "no branch selected" 2
    validate_name "$branch" "branch"
  fi

  [[ -n "$repo" && -n "$branch" ]] || error_exit "INVALID_INPUT" "Usage: grove sync [<repo> [<branch>]] [base] - Run from within a worktree to auto-detect, or specify repo/branch." 2

  validate_name "$repo" "repository"
  validate_name "$branch" "branch"

  local git_dir; git_dir="$(git_dir_for "$repo")"
  ensure_bare_repo "$git_dir"

  # Load repo-specific config (may override DEFAULT_BASE)
  load_repo_config "$git_dir"

  local wt_path; wt_path="$(resolve_worktree_path "$repo" "$branch")" ||
    error_exit "WORKTREE_NOT_FOUND" "no matching worktree registered for '$repo' branch '$branch'" 3
  [[ -d "$wt_path" ]] || die_wt_not_found "$repo" "$wt_path"

  local app_url; app_url="$(worktree_url "$repo" "$branch" "$wt_path")"
  # As in cmd_pull: unknown only matters to post-sync hooks, which are guarded.
  local db_name; db_name="$(db_name_for "$repo" "$branch" "$wt_path")" || db_name=""

  # Use provided base, or the worktree's configured base, or default
  [[ -n "$base" ]] || base="$(worktree_base_for "$wt_path" "$DEFAULT_BASE")"

  # Validate base ref for security
  validate_git_ref "$base" "base ref"

  [[ "$JSON_OUTPUT" != true ]] && info "Fetching latest..."
  git --git-dir="$git_dir" fetch --all --prune --quiet ||
    error_exit "GIT_ERROR" "fetch failed. Sync stopped before rebasing onto stale refs" 4

  # Check for uncommitted changes
  if [[ -n "$(git -C "$wt_path" status --porcelain 2>/dev/null)" ]]; then
    if [[ "$JSON_OUTPUT" == true ]]; then
      json_escape "$base"; local _je_base="$REPLY"
      format_json "{\"success\": false, \"base\": \"$_je_base\", \"conflicts\": false, \"dirty\": true, \"commits_rebased\": 0, \"message\": \"worktree has uncommitted changes, commit or stash them first\"}"
      # Match text mode's curated GIT_ERROR exit (4) rather than a bare 1.
      return 4
    fi
    error_exit "GIT_ERROR" "worktree has uncommitted changes, commit or stash them first" 4
  fi

  # JSON output mode
  if [[ "$JSON_OUTPUT" == true ]]; then
    local sync_output sync_exit_code=0
    sync_output="$(LC_ALL=C git -C "$wt_path" rebase "$base" 2>&1)" || sync_exit_code=$?

    local conflicts=false commits_rebased=0

    if (( sync_exit_code != 0 )) && [[ "$sync_output" == *"CONFLICT"* ]]; then
      conflicts=true
    fi

    # On any rebase failure, abort to restore the pre-sync state (don't leave the worktree mid-rebase)
    if (( sync_exit_code != 0 )); then
      git -C "$wt_path" rebase --abort 2>/dev/null || true
    fi

    # Extract commit count from rebase output (e.g., "Rebasing (3/5)" or count applied commits)
    if [[ "$sync_output" =~ Successfully\ rebased\ and\ updated ]]; then
      # Count commits between base and HEAD after successful rebase
      commits_rebased="$(git -C "$wt_path" rev-list --count "$base"..HEAD 2>/dev/null)" || commits_rebased=0
    fi

    local success_bool; [[ $sync_exit_code -eq 0 ]] && success_bool="true" || success_bool="false"
    json_escape "$base"; local _je_base2="$REPLY"
    json_escape "$sync_output"; local _je_sync="$REPLY"
    format_json "{\"success\": $success_bool, \"base\": \"$_je_base2\", \"conflicts\": $conflicts, \"dirty\": false, \"commits_rebased\": $commits_rebased, \"message\": \"$_je_sync\"}"

    # Run post-sync hooks even for JSON output (only on success)
    if (( sync_exit_code == 0 )); then
      skip_hooks_without_database "post-sync" "$repo" "$branch" "$db_name" ||
        run_hooks "post-sync" "$repo" "$branch" "$wt_path" "$app_url" "$db_name" >/dev/null 2>&1
    fi
    # Normalise the failure exit to grove's curated GIT_ERROR code (4) so JSON and text
    # modes agree; raw git status (often 1) is meaningless to callers. Keep 0 on success.
    (( sync_exit_code == 0 )) && return 0
    return 4
  fi

  # Text output mode
  info "Rebasing ${C_MAGENTA}$branch${C_RESET} onto ${C_DIM}$base${C_RESET}..."
  if ! git -C "$wt_path" rebase "$base"; then
    # Abort to restore the pre-sync state rather than leaving the worktree mid-rebase
    git -C "$wt_path" rebase --abort 2>/dev/null || true
    error_exit "GIT_ERROR" "rebase onto '$base' hit conflicts - aborted and restored; resolve and retry manually" 4
  fi
  ok "Sync complete"

  # Run post-sync hooks
  skip_hooks_without_database "post-sync" "$repo" "$branch" "$db_name" ||
    run_hooks "post-sync" "$repo" "$branch" "$wt_path" "$app_url" "$db_name"
}

# cmd_prune — Prune stale worktree references and optionally delete merged branches
cmd_prune() {
  local repo="${1:-}"

  # Multi-repo parallel mode (not supported with JSON)
  if [[ "${ALL_REPOS:-false}" == true ]]; then
    [[ "$JSON_OUTPUT" == true ]] && error_exit "INVALID_INPUT" "JSON output not supported with --all-repos" 2

    info "Pruning all repositories in parallel..."
    print -r -- ""

    # Build operations for the shared parallel runner using the documented
    # "<label>|<path>|<command>" convention (see lib/09-parallel.sh). The run
    # directory is the bare repo itself, so git finds it without the path ever
    # entering the command string: the runner executes that string with sh -c,
    # and an interpolated directory name would run as shell code. The runner
    # enforces GROVE_MAX_PARALLEL and counts a missing result file as a failure.
    local operations=()
    local git_dir repo_name
    for git_dir in "$HERD_ROOT"/*.git(N); do
      [[ -d "$git_dir" ]] || continue
      repo_name="${${git_dir:t}%.git}"
      parallel_op "$repo_name" "$git_dir" "git worktree prune -v"
      operations+=("$REPLY")
    done

    if (( ${#operations[@]} == 0 )); then
      dim "No repositories found."
      return 0
    fi

    # Capture the totals from parallel_run's result handler so we can notify afterwards.
    local _prune_success=0 _prune_failed=0
    _prune_all_results() {
      _prune_success="$1"; _prune_failed="$2"
      report_results "$1" "$2" "$3"
    }
    # parallel_run returns 1 when any job fails; still notify, then report it.
    parallel_run _prune_all_results "${operations[@]}" || true

    notify "grove prune" "Completed: $_prune_success success, $_prune_failed failed"
    return $(( _prune_failed == 0 ? 0 : 1 ))
  fi

  # Single repo mode
  [[ -n "$repo" ]] || error_exit "INVALID_INPUT" "Usage: grove prune <repo> - Use --all-repos to prune across all repositories." 2

  validate_name "$repo" "repository"

  local git_dir; git_dir="$(git_dir_for "$repo")"
  ensure_bare_repo "$git_dir"

  # Determine the base branch to compare against: the repo's configured base, with
  # sensible fallbacks. Avoids hardcoding origin/staging on main-based repos.
  load_repo_config "$git_dir"
  local base="$DEFAULT_BASE"
  if ! git --git-dir="$git_dir" rev-parse --verify --quiet "$base" >/dev/null 2>&1; then
    if git --git-dir="$git_dir" rev-parse --verify --quiet origin/main >/dev/null 2>&1; then
      base="origin/main"
    elif git --git-dir="$git_dir" rev-parse --verify --quiet origin/master >/dev/null 2>&1; then
      base="origin/master"
    fi
  fi

  [[ "$JSON_OUTPUT" != true ]] && info "Looking for branches merged into ${base}..."

  # Get clean merged-branch names (no '* '/'+ ' markers), excluding protected branches
  # by exact name (is_protected_branch), not a loose substring grep.
  local base_ref head_ref
  base_ref="$(git --git-dir="$git_dir" rev-parse --symbolic-full-name --verify "$base")" ||
    error_exit "GIT_ERROR" "cannot resolve comparison base '$base'" 4
  head_ref="$(git --git-dir="$git_dir" symbolic-ref -q HEAD)" || head_ref=""
  local merged_raw; merged_raw="$(git --git-dir="$git_dir" branch --merged "$base" --format='%(refname:short)' 2>/dev/null)" ||
    error_exit "GIT_ERROR" "cannot list branches merged into '$base'" 4

  # Prune stale worktrees and capture output. Force LC_ALL=C so the verbose output
  # stays in English — we screen-scrape "Removing" below to count pruned refs, and a
  # localised git would silently report zero on non-English systems.
  [[ "$JSON_OUTPUT" != true ]] && info "Pruning stale worktrees..."
  local prune_output; prune_output="$(LC_ALL=C git --git-dir="$git_dir" worktree prune -v 2>&1)" || true
  local stale_refs_pruned=0
  if [[ -n "$prune_output" ]]; then
    # Count "Removing …" lines in zsh (no print | grep pipeline).
    local -a prune_lines=("${(@f)prune_output}")
    stale_refs_pruned=${#${(M)prune_lines:#*Removing*}}
  fi
  [[ "$JSON_OUTPUT" != true ]] && [[ -n "$prune_output" ]] && print -r -- "$prune_output"

  local merged="" nl=$'\n'
  local branch_line
  while IFS= read -r branch_line; do
    # Trim leading/trailing whitespace using Zsh parameter expansion
    branch_line="${branch_line#"${branch_line%%[![:space:]]*}"}"
    branch_line="${branch_line%"${branch_line##*[![:space:]]}"}"
    [[ -n "$branch_line" ]] || continue
    [[ "refs/heads/$branch_line" == "$base_ref" || "refs/heads/$branch_line" == "$head_ref" ]] && continue
    is_protected_branch "$branch_line" && continue
    # $'\n' stays literal inside "${…:+…}", so join with a newline variable.
    merged+="${merged:+$nl}$branch_line"
  done <<< "$merged_raw"

  # JSON output mode
  if [[ "$JSON_OUTPUT" == true ]]; then
    local merged_branches=()
    local branches_found=0 branches_deleted=0
    local deleted
    json_escape "$base"; local _je_base="$REPLY"

    if [[ -n "$merged" ]]; then
      while IFS= read -r b; do
        [[ -n "$b" ]] || continue
        branches_found=$((branches_found + 1))
        deleted=false
        if [[ "$FORCE" == true ]]; then
          if git --git-dir="$git_dir" branch -D "$b" >/dev/null 2>&1; then
            deleted=true
            branches_deleted=$((branches_deleted + 1))
          fi
        fi
        json_escape "$b"; merged_branches+=("{\"name\":\"$REPLY\",\"deleted\":$deleted,\"reason\":\"merged to $_je_base\"}")
      done <<< "$merged"
    fi

    json_escape "$repo"; local _je_repo3="$REPLY"
    format_json "{\
\"repo\":\"$_je_repo3\",\
\"stale_refs_pruned\":$stale_refs_pruned,\
\"merged_branches\":[${(j:,:)merged_branches}],\
\"summary\":{\"branches_found\":$branches_found,\"branches_deleted\":$branches_deleted}\
}"
    return 0
  fi

  # Text output mode
  if [[ -n "$merged" ]]; then
    print -r -- ""
    warn "The following branches appear to be merged:"
    print -r -- "$merged" | while read -r b; do
      [[ -n "$b" ]] && print -r -- "  ${C_DIM}$b${C_RESET}"
    done
    print -r -- ""

    if [[ "$FORCE" == true ]]; then
      print -r -- "$merged" | while read -r b; do
        [[ -n "$b" ]] && git --git-dir="$git_dir" branch -D "$b" 2>/dev/null && ok "Deleted $b"
      done
    else
      dim "Run with -f to delete merged branches"
    fi
  else
    ok "No merged branches to clean up"
  fi

  ok "Prune complete"
}

# cmd_log — Show recent commit log for a worktree
cmd_log() {
  local repo="" branch="" count=5
  local args=()

  # Parse arguments - handle -n flag
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -n)
        shift
        if [[ -n "${1:-}" && "$1" =~ ^[0-9]+$ ]]; then
          count="$1"
          shift
        else
          error_exit "INVALID_INPUT" "Usage: grove log <repo> <branch> [--json] [-n <count>]" 2
        fi
        ;;
      -n*)
        # Handle -n5 format (no space)
        count="${1#-n}"
        if [[ ! "$count" =~ ^[0-9]+$ ]]; then
          error_exit "INVALID_INPUT" "Usage: grove log <repo> <branch> [--json] [-n <count>]" 2
        fi
        shift
        ;;
      *)
        args+=("$1")
        shift
        ;;
    esac
  done

  # Extract repo and branch from remaining args
  repo="${args[1]:-}"
  branch="${args[2]:-}"

  # Auto-detect from current directory if no args
  if [[ -z "$repo" ]] && detect_current_worktree; then
    repo="$DETECTED_REPO"
    branch="$DETECTED_BRANCH"
  fi

  # Handle fzf selection if branch not provided
  if [[ -n "$repo" && -z "$branch" ]] && command -v fzf >/dev/null 2>&1; then
    validate_name "$repo" "repository"
    branch="$(select_branch_fzf "$repo" "Select worktree")" || error_exit "INVALID_INPUT" "no branch selected" 2
    validate_name "$branch" "branch"
  fi

  [[ -n "$repo" && -n "$branch" ]] || error_exit "INVALID_INPUT" "Usage: grove log <repo> <branch> [--json] [-n <count>]" 2

  validate_name "$repo" "repository"
  validate_name "$branch" "branch"

  local wt_path; wt_path="$(resolve_worktree_path "$repo" "$branch")" ||
    error_exit "WORKTREE_NOT_FOUND" "no matching worktree registered for '$repo' branch '$branch'" 3
  [[ -d "$wt_path" ]] || die_wt_not_found "$repo" "$wt_path"

  # JSON output mode
  if [[ "$JSON_OUTPUT" == true ]]; then
    local commits_json=()
    local log_output sha msg author date_iso

    # Fields: full sha, author name, ISO date, subject. Split on the ASCII unit
    # separator (0x1f), which cannot appear in them, and keep the subject last so
    # even a stray separator stays inside it. A '|' in a subject used to shift
    # text into the author and date fields.
    while IFS=$'\x1f' read -r sha author date_iso msg; do
      [[ -z "$sha" ]] && continue
      # Truncate SHA to 7 chars for display
      local short_sha="${sha:0:7}"
      json_escape "$short_sha"; local _je_sha="$REPLY"
      json_escape "$msg"; local _je_msg="$REPLY"
      json_escape "$author"; local _je_auth="$REPLY"
      json_escape "$date_iso"; local _je_date="$REPLY"
      commits_json+=("{\"sha\": \"$_je_sha\", \"message\": \"$_je_msg\", \"author\": \"$_je_auth\", \"date\": \"$_je_date\"}")
    done < <(git -C "$wt_path" log --format='%H%x1f%an%x1f%aI%x1f%s' -n "$count" 2>/dev/null || true)

    format_json "{\"commits\": [${(j:, :)commits_json}]}"
    return 0
  fi

  # Text output mode (original behaviour)
  local base; base="$(worktree_base_for "$wt_path" "$DEFAULT_BASE")"

  print -r -- ""
  print -r -- "${C_BOLD}Recent commits in ${C_MAGENTA}$branch${C_RESET} ${C_DIM}(vs $base)${C_RESET}"
  print -r -- ""

  git -C "$wt_path" log --oneline --graph -n "$count" "$base"..HEAD 2>/dev/null || \
    git -C "$wt_path" log --oneline --graph -n "$count"

  print -r -- ""
}

# cmd_diff — Show diff stats between a worktree and its base branch
cmd_diff() {
  local repo="${1:-}"; local branch="${2:-}"; local base="${3:-}"

  # Auto-detect from current directory if no args
  if [[ -z "$repo" ]] && detect_current_worktree; then
    repo="$DETECTED_REPO"
    branch="$DETECTED_BRANCH"
  fi

  # Handle fzf selection if branch not provided
  if [[ -n "$repo" && -z "$branch" ]] && command -v fzf >/dev/null 2>&1; then
    validate_name "$repo" "repository"
    branch="$(select_branch_fzf "$repo" "Select worktree to diff")" || error_exit "INVALID_INPUT" "no branch selected" 2
    validate_name "$branch" "branch"
  fi

  [[ -n "$repo" && -n "$branch" ]] || error_exit "INVALID_INPUT" "Usage: grove diff [<repo> [<branch>]] [base] - Run from within a worktree to auto-detect, or specify repo/branch. Default base: $DEFAULT_BASE" 2

  validate_name "$repo" "repository"
  validate_name "$branch" "branch"

  local git_dir; git_dir="$(git_dir_for "$repo")"
  local wt_path; wt_path="$(resolve_worktree_path "$repo" "$branch")" ||
    error_exit "WORKTREE_NOT_FOUND" "no matching worktree registered for '$repo' branch '$branch'" 3

  ensure_bare_repo "$git_dir"
  [[ -d "$wt_path" ]] || die_wt_not_found "$repo" "$wt_path"

  # Load repo-specific config (may override DEFAULT_BASE)
  load_repo_config "$git_dir"

  # Use provided base, or the worktree's configured base, or default
  [[ -n "$base" ]] || base="$(worktree_base_for "$wt_path" "$DEFAULT_BASE")"

  # Validate base ref for security
  validate_git_ref "$base" "base ref"

  # Fetch to ensure we have latest base
  [[ "$JSON_OUTPUT" != true ]] && info "Fetching latest..."
  cached_fetch "$git_dir" --all --prune --quiet || { [[ "$JSON_OUTPUT" != true ]] && warn "Fetch failed (continuing with local refs)"; }

  # Check if base exists
  if ! git -C "$wt_path" rev-parse --verify "$base" >/dev/null 2>&1; then
    error_exit "BRANCH_NOT_FOUND" "base branch '$base' not found, try: origin/main, origin/staging, or origin/master" 3
  fi

  # Get stats
  local commits; commits="$(git -C "$wt_path" rev-list --count "$base"..HEAD 2>/dev/null)" || commits="?"
  local files; files="$(git -C "$wt_path" diff --stat "$base"...HEAD 2>/dev/null | tail -1)" || files=""

  # JSON output mode
  if [[ "$JSON_OUTPUT" == true ]]; then
    local commits_num="$commits"
    [[ "$commits_num" =~ ^[0-9]+$ ]] || commits_num=0
    json_escape "$repo"; local _je_repo="$REPLY"
    json_escape "$branch"; local _je_branch="$REPLY"
    json_escape "$base"; local _je_base="$REPLY"
    json_escape "$files"; local _je_files="$REPLY"
    format_json "{\"repo\":\"$_je_repo\",\"branch\":\"$_je_branch\",\"base\":\"$_je_base\",\"commits\":$commits_num,\"summary\":\"$_je_files\"}"
    return 0
  fi

  print -r -- ""
  print -r -- "${C_BOLD}Diff: ${C_MAGENTA}$branch${C_RESET} ${C_DIM}vs${C_RESET} ${C_CYAN}$base${C_RESET}"
  print -r -- ""
  print -r -- "  ${C_DIM}Commits:${C_RESET} $commits"
  [[ -n "$files" ]] && print -r -- "  ${C_DIM}Summary:${C_RESET} $files"
  print -r -- ""

  # Show the diff
  git -C "$wt_path" diff "$base"...HEAD --stat

  print -r -- ""
  dim "  For full diff: git -C \"$wt_path\" diff ${base}...HEAD"
  dim "  For patch:     git -C \"$wt_path\" diff ${base}...HEAD > changes.patch"
  print -r -- ""
}

# cmd_summary — Show comprehensive summary of a worktree vs its base branch
cmd_summary() {
  local repo="${1:-}"; local branch="${2:-}"; local base="${3:-}"

  # Auto-detect from current directory if no args
  if [[ -z "$repo" ]] && detect_current_worktree; then
    repo="$DETECTED_REPO"
    branch="$DETECTED_BRANCH"
  fi

  # Handle fzf selection if branch not provided
  if [[ -n "$repo" && -z "$branch" ]] && command -v fzf >/dev/null 2>&1; then
    validate_name "$repo" "repository"
    branch="$(select_branch_fzf "$repo" "Select worktree to summarise")" || error_exit "INVALID_INPUT" "no branch selected" 2
    validate_name "$branch" "branch"
  fi

  [[ -n "$repo" && -n "$branch" ]] || error_exit "INVALID_INPUT" "Usage: grove summary [<repo> [<branch>]] [base] - Run from within a worktree to auto-detect, or specify repo/branch." 2

  validate_name "$repo" "repository"
  validate_name "$branch" "branch"

  local git_dir; git_dir="$(git_dir_for "$repo")"
  ensure_bare_repo "$git_dir"

  # Load repo-specific config (may override DEFAULT_BASE)
  load_repo_config "$git_dir"

  local wt_path; wt_path="$(resolve_worktree_path "$repo" "$branch")" ||
    error_exit "WORKTREE_NOT_FOUND" "no matching worktree registered for '$repo' branch '$branch'" 3
  [[ -d "$wt_path" ]] || die_wt_not_found "$repo" "$wt_path"

  # Use provided base, or the worktree's configured base, or default
  [[ -n "$base" ]] || base="$(worktree_base_for "$wt_path" "$DEFAULT_BASE")"

  # Validate base ref for security
  validate_git_ref "$base" "base ref"

  # Best-effort fetch for up-to-date comparison (non-fatal if offline)
  [[ "$JSON_OUTPUT" != true ]] && info "Fetching latest..."
  cached_fetch "$git_dir" --all --prune --quiet || { [[ "$JSON_OUTPUT" != true ]] && warn "Fetch failed (continuing with local refs)"; }

  if ! git -C "$wt_path" rev-parse --verify "$base" >/dev/null 2>&1; then
    error_exit "BRANCH_NOT_FOUND" "base branch '$base' not found, try: origin/main, origin/staging, or origin/master" 3
  fi

  local counts; counts="$(get_ahead_behind "$wt_path" "$base")"
  local ahead="${counts%% *}" behind="${counts##* }"
  if [[ "$JSON_OUTPUT" == true && ( "$ahead" != <-> || "$behind" != <-> ) ]]; then
    error_exit "GIT_ERROR" "cannot determine commit counts for '$branch' against '$base'" 4
  fi

  local st; st="$(git -C "$wt_path" status --porcelain 2>/dev/null || true)"
  local change_count=0 staged=0 modified=0 untracked=0
  if [[ -n "$st" ]]; then
    change_count="$(count_lines "$st")"
    local status_counts
    status_counts="$(count_git_status_types "$st")"
    staged="${status_counts%% *}"
    local rest="${status_counts#* }"
    modified="${rest%% *}"
    untracked="${rest##* }"
  fi

  # get_ahead_behind's left/right counts are exactly base..HEAD and HEAD..base,
  # so the totals reuse them rather than running rev-list twice more.
  local ahead_total="$ahead" behind_total="$behind"

  local shortstat; shortstat="$(git -C "$wt_path" diff --shortstat --no-color "$base"...HEAD 2>/dev/null || true)"
  local diffstat; diffstat="$(git -C "$wt_path" diff --stat --no-color "$base"...HEAD 2>/dev/null || true)"

  # JSON output mode
  if [[ "$JSON_OUTPUT" == true ]]; then
    local ahead_commits=() behind_commits=()
    local line="" sha="" subject=""

    while IFS= read -r line; do
      [[ -n "$line" ]] || continue
      sha="${line%% *}"
      subject="${line#* }"
      json_escape "$sha"; local _je_sha="$REPLY"
      json_escape "$subject"; local _je_subj="$REPLY"
      ahead_commits+=("{\"sha\":\"$_je_sha\",\"subject\":\"$_je_subj\"}")
    done < <(git -C "$wt_path" log --oneline --no-decorate -n 10 "$base"..HEAD 2>/dev/null || true)

    while IFS= read -r line; do
      [[ -n "$line" ]] || continue
      sha="${line%% *}"
      subject="${line#* }"
      json_escape "$sha"; _je_sha="$REPLY"
      json_escape "$subject"; _je_subj="$REPLY"
      behind_commits+=("{\"sha\":\"$_je_sha\",\"subject\":\"$_je_subj\"}")
    done < <(git -C "$wt_path" log --oneline --no-decorate -n 10 HEAD.."$base" 2>/dev/null || true)

    local diff_summary=""
    if [[ -n "$diffstat" ]]; then
      diff_summary="$(print -r -- "$diffstat" | tail -1)"
    fi

    json_escape "$repo"; local _je_repo="$REPLY"
    json_escape "$branch"; local _je_branch="$REPLY"
    json_escape "$wt_path"; local _je_path="$REPLY"
    json_escape "$base"; local _je_base="$REPLY"
    json_escape "${shortstat:-}"; local _je_stat="$REPLY"
    json_escape "$diff_summary"; local _je_diff="$REPLY"
    format_json "{\
\"repo\":\"$_je_repo\",\
\"branch\":\"$_je_branch\",\
\"path\":\"$_je_path\",\
\"base\":\"$_je_base\",\
\"ahead\":$ahead,\
\"behind\":$behind,\
\"ahead_commits_total\":$ahead_total,\
\"behind_commits_total\":$behind_total,\
\"uncommitted\":{\"total\":$change_count,\"staged\":$staged,\"modified\":$modified,\"untracked\":$untracked},\
\"diff\":{\"shortstat\":\"$_je_stat\",\"summary\":\"$_je_diff\"},\
\"ahead_commits\":[${(j:,:)ahead_commits}],\
\"behind_commits\":[${(j:,:)behind_commits}]\
}"
    return 0
  fi

  print -r -- ""
  print -r -- "${C_BOLD}Summary:${C_RESET} ${C_CYAN}$repo${C_RESET} / ${C_MAGENTA}$branch${C_RESET}"
  print -r -- ""
  print -r -- "  ${C_DIM}Path:${C_RESET} ${C_CYAN}$wt_path${C_RESET}"
  print -r -- "  ${C_DIM}Base:${C_RESET} ${C_DIM}$base${C_RESET}"
  print -r -- "  ${C_DIM}Sync:${C_RESET} ${C_GREEN}↑$ahead${C_RESET} ${C_RED}↓$behind${C_RESET}"
  print -r -- ""

  print -r -- "${C_BOLD}Working Tree${C_RESET}"
  if [[ -n "$st" ]]; then
    print -r -- "  ${C_DIM}Changes:${C_RESET} ${C_YELLOW}$change_count${C_RESET} total (${C_GREEN}$staged staged${C_RESET}, ${C_YELLOW}$modified modified${C_RESET}, ${C_DIM}$untracked untracked${C_RESET})"
    local shown=0
    print -r -- ""
    local status_short; status_short="$(git -C "$wt_path" status --short 2>/dev/null)"
    print -r -- "${C_DIM}$(first_n_lines "$status_short" 20)${C_RESET}"
    shown="$(count_lines "$status_short")"
    if (( shown > 20 )); then
      print -r -- "${C_DIM}... and $((shown - 20)) more${C_RESET}"
    fi
  else
    print -r -- "  ${C_GREEN}● Clean${C_RESET}"
  fi
  print -r -- ""

  print -r -- "${C_BOLD}Commits${C_RESET}"
  if (( ahead_total > 0 )); then
    print -r -- "  ${C_DIM}Ahead of base:${C_RESET} ${C_GREEN}$ahead_total${C_RESET}"
    git -C "$wt_path" log --oneline --no-decorate -n 10 "$base"..HEAD 2>/dev/null || true
    (( ahead_total > 10 )) && print -r -- "${C_DIM}... and $((ahead_total - 10)) more${C_RESET}"
  else
    print -r -- "  ${C_DIM}Ahead of base:${C_RESET} 0"
  fi
  print -r -- ""
  if (( behind_total > 0 )); then
    print -r -- "  ${C_DIM}Behind base:${C_RESET} ${C_RED}$behind_total${C_RESET}"
    git -C "$wt_path" log --oneline --no-decorate -n 10 HEAD.."$base" 2>/dev/null || true
    (( behind_total > 10 )) && print -r -- "${C_DIM}... and $((behind_total - 10)) more${C_RESET}"
  else
    print -r -- "  ${C_DIM}Behind base:${C_RESET} 0"
  fi
  print -r -- ""

  print -r -- "${C_BOLD}Diff (tree)${C_RESET} ${C_DIM}($branch vs $base)${C_RESET}"
  if [[ -n "$shortstat" ]]; then
    print -r -- "  ${C_DIM}$shortstat${C_RESET}"
  else
    print -r -- "  ${C_GREEN}No changes${C_RESET}"
  fi
  if [[ -n "$diffstat" ]]; then
    local lines=("${(@f)diffstat}")
    local total_lines=${#lines[@]}
    local summary_line="${lines[-1]}"
    local max_files=15

    print -r -- ""
    local i=1
    while (( i < total_lines && i <= max_files )); do
      print -r -- "  ${C_DIM}${lines[$i]}${C_RESET}"
      i=$((i + 1))
    done
    if (( total_lines > max_files + 1 )); then
      print -r -- "  ${C_DIM}... and $((total_lines - max_files - 1)) more file(s)${C_RESET}"
    fi
    print -r -- ""
    print -r -- "  ${C_DIM}$summary_line${C_RESET}"
  fi
  print -r -- ""

  dim "Next: grove diff \"$repo\" \"$branch\" \"$base\" | grove sync \"$repo\" \"$branch\" \"$base\""
  print -r -- ""
}

# cmd_changes — Get uncommitted file changes for a worktree
# Returns files with status codes (M=modified, A=added, D=deleted, ?=untracked)
cmd_changes() {
  local repo="${1:-}"; local branch="${2:-}"

  # Auto-detect from current directory if no args
  if [[ -z "$repo" ]] && detect_current_worktree; then
    repo="$DETECTED_REPO"
    branch="$DETECTED_BRANCH"
  fi

  # Handle fzf selection if branch not provided
  if [[ -n "$repo" && -z "$branch" ]] && command -v fzf >/dev/null 2>&1; then
    validate_name "$repo" "repository"
    branch="$(select_branch_fzf "$repo" "Select worktree")" || error_exit "INVALID_INPUT" "no branch selected" 2
    validate_name "$branch" "branch"
  fi

  [[ -n "$repo" && -n "$branch" ]] || error_exit "INVALID_INPUT" "Usage: grove changes <repo> <branch> [--json]" 2

  validate_name "$repo" "repository"
  validate_name "$branch" "branch"

  local wt_path; wt_path="$(resolve_worktree_path "$repo" "$branch")" ||
    error_exit "WORKTREE_NOT_FOUND" "no matching worktree registered for '$repo' branch '$branch'" 3
  [[ -d "$wt_path" ]] || die_wt_not_found "$repo" "$wt_path"

  # Get git status in porcelain format. core.quotePath=false keeps non-ASCII
  # names readable instead of C-quoted octal escapes.
  local st; st="$(git -c core.quotePath=false -C "$wt_path" status --porcelain 2>/dev/null)" || st=""

  # JSON output mode
  if [[ "$JSON_OUTPUT" == true ]]; then
    local files_json=()

    if [[ -n "$st" ]]; then
      # Re-read with -z: NUL-separated entries are never quoted (paths with
      # quotes, backslashes or newlines arrive verbatim) and a rename is
      # "XY new\0old\0" rather than an ambiguous "old -> new".
      local -a entries=("${(@0)$(git -C "$wt_path" status --porcelain -z 2>/dev/null)}")
      # Declare loop variables outside the loop to avoid zsh re-declaration issues
      local line status_code file_path simple_status
      local -i i=1
      while (( i <= ${#entries} )); do
        line="${entries[i]}"
        i+=1
        [[ -z "$line" ]] && continue

        # Porcelain format: XY <path> (XY is the two-character status)
        status_code="${line:0:2}"
        file_path="${line:3}"

        # Simplify status code for JSON output
        # M = modified, A = added, D = deleted, R = renamed, C = copied, ? = untracked
        case "$status_code" in
          "??")  simple_status="?" ;;
          "!!")  simple_status="!" ;;  # Ignored
          " M"|"M "|"MM") simple_status="M" ;;
          " A"|"A "|"AM") simple_status="A" ;;
          " D"|"D ") simple_status="D" ;;
          R?)  simple_status="R" ;;
          C?)  simple_status="C" ;;
          "U"*|*"U")  simple_status="U" ;;  # Unmerged
          *)  simple_status="${${status_code// /}:0:1}" ;;  # First non-space char
        esac

        # A rename or copy (index side) is followed by its source path; skip it.
        [[ "$status_code" == [RC]? ]] && i+=1

        json_escape "$file_path"; files_json+=("{\"path\": \"$REPLY\", \"status\": \"$simple_status\"}")
      done
    fi

    format_json "{\"files\": [${(j:, :)files_json}]}"
    return 0
  fi

  # Text output mode
  print -r -- ""
  print -r -- "${C_BOLD}Uncommitted changes in ${C_MAGENTA}$branch${C_RESET}"
  print -r -- ""

  if [[ -z "$st" ]]; then
    print -r -- "  ${C_GREEN}No uncommitted changes${C_RESET}"
  else
    local count; count="$(count_lines "$st")"
    print -r -- "  ${C_YELLOW}$count${C_RESET} file(s) with changes:"
    print -r -- ""

    # Show status with colours
    local line
    while IFS= read -r line; do
      [[ -z "$line" ]] && continue
      local status_code="${line:0:2}"
      local file_path="${line:3}"

      case "$status_code" in
        "??")
          print -r -- "  ${C_DIM}?${C_RESET}  ${C_DIM}$file_path${C_RESET}"
          ;;
        " M"|"M "|"MM")
          print -r -- "  ${C_YELLOW}M${C_RESET}  $file_path"
          ;;
        " A"|"A "|"AM")
          print -r -- "  ${C_GREEN}A${C_RESET}  $file_path"
          ;;
        " D"|"D ")
          print -r -- "  ${C_RED}D${C_RESET}  $file_path"
          ;;
        R?)
          print -r -- "  ${C_CYAN}R${C_RESET}  $file_path"
          ;;
        *)
          print -r -- "  ${C_MAGENTA}${status_code}${C_RESET} $file_path"
          ;;
      esac
    done <<< "$st"
  fi

  print -r -- ""
}
