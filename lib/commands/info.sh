#!/usr/bin/env zsh
# info.sh - Information and status commands

# Display a single worktree entry for cmd_ls (text or JSON)
#
# In JSON mode, sets REPLY to a JSON object string.
# In text mode, prints formatted worktree details to stdout.
#
# Arguments:
#   $1 - index number
#   $2 - worktree path
#   $3 - branch name
#   $4 - HEAD ref (for detached worktrees)
#   $5 - repository name
_display_worktree() {
  local idx="$1" wt_path="$2" branch="$3" head="$4" repo="$5"
  local base; base="$(worktree_base_for "$wt_path")"
  local observed_head='' observed_base=''
  if [[ "$JSON_OUTPUT" == true ]]; then
    observed_head="$(git -C "$wt_path" rev-parse --verify HEAD 2>/dev/null)" || observed_head=''
    observed_base="$(git -C "$wt_path" rev-parse --verify "$base^{commit}" 2>/dev/null)" || observed_base=''
  fi
  local folder="${wt_path:t}"
  # Detached worktrees arrive with the "(detached)" sentinel as their branch.
  # Normalise to an empty branch + a HEAD ref so downstream branch logic skips
  # cleanly and the detached worktree renders via its short SHA (still visible).
  if [[ "$branch" == "$GROVE_DETACHED_BRANCH" ]]; then
    branch=""
    [[ -n "$head" ]] || head="$(git -C "$wt_path" rev-parse HEAD 2>/dev/null || true)"
  fi
  # One APP_URL parser for ls, info and recent (worktree_url): a '#' inside
  # the URL (a fragment route) is kept, and only http(s) values are trusted.
  local url; url="$(worktree_url "$repo" "$branch" "$wt_path")" || url=""
  [[ -z "$url" ]] && url="https://${folder}.test"

  # Use cached status if available, fallback to direct git calls
  local sha dirty_status state_icon state_color state_text ahead behind
  local dirty=false
  local mismatch=false

  if has_cached_status "$wt_path"; then
    # get_cached_status sets REPLY; calling it directly avoids a subshell each.
    get_cached_status "$wt_path" sha >/dev/null; sha="$REPLY"
    get_cached_status "$wt_path" dirty >/dev/null; dirty_status="$REPLY"
    get_cached_status "$wt_path" ahead >/dev/null; ahead="$REPLY"
    get_cached_status "$wt_path" behind >/dev/null; behind="$REPLY"

    if [[ "$dirty_status" == "dirty" ]]; then
      get_cached_status "$wt_path" changes >/dev/null
      local changes="$REPLY"
      state_icon="◐"
      state_color="$C_YELLOW"
      state_text="$changes uncommitted"
      dirty=true
    else
      state_icon="●"
      state_color="$C_GREEN"
      state_text="clean"
    fi
  else
    # Fallback to direct git calls
    sha="$(git -C "$wt_path" rev-parse --short HEAD 2>/dev/null || true)"
    local st status_unknown=false
    if ! st="$(git_status_bounded "$wt_path" --porcelain 2>/dev/null)" && [[ -e "$wt_path/.git" ]]; then status_unknown=true; fi
    state_icon="●"
    state_color="$C_GREEN"
    state_text="clean"

    if [[ "$status_unknown" == true ]]; then
      # An unread worktree must never pass as clean; JSON's dirty is a plain boolean.
      state_icon="?"
      state_color="$C_YELLOW"
      state_text="status unknown"
      dirty=true
    elif [[ -n "$st" ]]; then
      local changes="$(count_lines "$st")"
      state_icon="◐"
      state_color="$C_YELLOW"
      state_text="$changes uncommitted"
      dirty=true
    fi

    # Same measure as the cache: ahead/behind the branch's upstream.
    _worktree_status_record "$wt_path" "" || REPLY=""
    local -a rec=("${(@s:|:)REPLY}")
    ahead="${rec[3]:-$GROVE_UNKNOWN}"
    behind="${rec[4]:-$GROVE_UNKNOWN}"
  fi

  # Check for branch/directory mismatch
  local match_result="" expected_slug=""
  if [[ -n "$branch" ]]; then
    match_result="$(check_branch_directory_match "$wt_path" "$branch" "$repo")"
    if [[ "$match_result" == mismatch\|* ]]; then
      mismatch=true
      expected_slug="${match_result#mismatch|}"
    fi
  fi

  # Git's worktree lock (`grove lock`): removal is refused until it is unlocked.
  local locked=false lock_reason=""
  if worktree_lock_reason "$(git_dir_for "$repo")" "$wt_path"; then
    locked=true
    lock_reason="$REPLY"
  fi

  # Calculate health score
  local health_result; health_result="$(calculate_health_score "$wt_path")"
  local health_grade="${health_result%%|*}"
  local health_rest="${health_result#*|}"
  local health_score="${health_rest%%|*}"
  local health_issues="${health_rest#*|}"
  # Never embed anything but a number: a failure inside the scorer must not
  # leak text into the JSON contract.
  if [[ ! "$health_score" =~ ^[0-9]+$ ]]; then
    health_grade="?" health_score=0 health_issues=""
  fi

  # Calculate new fields for enhanced JSON output
  local last_accessed="" merged=false stale=false

  if [[ "$JSON_OUTPUT" == true ]]; then
    # Get last accessed timestamp as ISO 8601
    last_accessed="$(get_last_accessed_iso "$wt_path")"

    # Derive merge status from health issues (avoids duplicate is_branch_merged
    # call). Unknown comparisons remain JSON null.
    if [[ ",$health_issues," != *",unmerged,"* && ",$health_issues," != *",merge-unknown,"* ]]; then
      merged=true
    fi

    [[ ",$health_issues," == *",merge-unknown,"* ]] && merged=null
    stale="$(is_branch_stale "$wt_path" "$base" "${GROVE_STALE_THRESHOLD:-50}")"
    local behind_base; behind_base="$(get_commits_behind "$wt_path" "$base")"
    [[ "$behind_base" == "$GROVE_UNKNOWN" ]] && behind_base=null
    local base_sha head_sha checked_at
    base_sha="$(git -C "$wt_path" rev-parse --verify "$base^{commit}" 2>/dev/null)" || base_sha=''
    head_sha="$(git -C "$wt_path" rev-parse --verify HEAD 2>/dev/null)" || head_sha=''
    if [[ -z "$head_sha" || -z "$base_sha" || "$head_sha" != "$observed_head" || "$base_sha" != "$observed_base" ]]; then
      merged=null stale=null behind_base=null
      health_grade='?' health_score=0
    fi
    checked_at="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
    json_escape "$base"; local je_base="$REPLY"
    local comparison="\"base_ref\":\"$je_base\",\"base_sha\":\"$base_sha\",\"head_sha\":\"$head_sha\",\"behind_base\":$behind_base,\"behind_threshold\":${GROVE_STALE_THRESHOLD:-50},\"checked_at\":\"$checked_at\""


    # Build JSON with new fields
    json_escape "$wt_path"; local _je_path="$REPLY"
    json_escape "$branch"; local _je_branch="$REPLY"
    json_escape "$sha"; local _je_sha="$REPLY"
    json_escape "$url"; local _je_url="$REPLY"
    local json_item="{"
    json_item+="\"path\": \"$_je_path\", "
    json_item+="\"branch\": \"$_je_branch\", "
    json_item+="\"sha\": \"$_je_sha\", "
    json_item+="\"url\": \"$_je_url\", "
    # Map the unknown sentinel ("?") to JSON null; a bare ? is invalid JSON and
    # would break the Tauri parser. Integer counts emit as bare numbers.
    local ahead_json="$ahead" behind_json="$behind"
    [[ "$ahead_json" == "$GROVE_UNKNOWN" ]] && ahead_json="null"
    [[ "$behind_json" == "$GROVE_UNKNOWN" ]] && behind_json="null"
    json_item+="\"dirty\": $dirty, "
    json_item+="\"ahead\": $ahead_json, "
    json_item+="\"behind\": $behind_json, "
    json_item+="\"mismatch\": $mismatch, "
    json_escape "$lock_reason"
    json_item+="\"locked\": $locked, \"lock_reason\": \"$REPLY\", "
    json_item+="\"health_grade\": \"$health_grade\", "
    json_item+="\"health_score\": $health_score, "
    # New fields for Phase 2/3
    if [[ -n "$last_accessed" ]]; then
      json_item+="\"lastAccessed\": \"$last_accessed\", "
    else
      json_item+="\"lastAccessed\": null, "
    fi
    json_item+="\"merged\": $merged, "
    json_item+="\"stale\": $stale, $comparison"
    json_item+="}"

    REPLY="$json_item"
  else
    format_health_indicator "$health_grade"
    print -r -- "${C_BOLD}[$idx]${C_RESET} $REPLY ${C_CYAN}$wt_path${C_RESET}"
    if [[ -n "$branch" ]]; then
      print -r -- "    ${C_DIM}branch${C_RESET}  ${C_MAGENTA}$branch${C_RESET}"
    else
      [[ -n "$head" ]] && print -r -- "    ${C_DIM}head${C_RESET}    ${C_YELLOW}${head:0:12}${C_RESET} (detached)"
    fi
    [[ -n "$sha" ]] && print -r -- "    ${C_DIM}sha${C_RESET}     ${C_DIM}$sha${C_RESET}"
    print -r -- "    ${C_DIM}state${C_RESET}   ${state_color}${state_icon} ${state_text}${C_RESET}"
    format_grade "$health_grade"
    print -r -- "    ${C_DIM}health${C_RESET}  $REPLY ${C_DIM}($health_score/100)${C_RESET}"
    # Show the sync line when either count is non-zero, or unknown ("?") — but
    # never feed the "?" sentinel into arithmetic.
    if [[ "$ahead" == "$GROVE_UNKNOWN" || "$behind" == "$GROVE_UNKNOWN" ]] || (( ahead > 0 || behind > 0 )); then
      print -r -- "    ${C_DIM}sync${C_RESET}    ${C_GREEN}↑$ahead${C_RESET} ${C_RED}↓$behind${C_RESET}"
    fi
    print -r -- "    ${C_DIM}url${C_RESET}     ${C_BLUE}$url${C_RESET}"
    print -r -- "    ${C_DIM}cd${C_RESET}      ${C_DIM}cd ${(q)wt_path}${C_RESET}"
    [[ "$locked" == true ]] && print -r -- "    ${C_DIM}locked${C_RESET}  ${C_YELLOW}yes${C_RESET}${lock_reason:+ ${C_DIM}($lock_reason)${C_RESET}}"
    if [[ "$mismatch" == true ]]; then
      print -r -- "    ${C_RED}MISMATCH${C_RESET} Directory name doesn't match branch!"
      print -r -- "      ${C_DIM}Expected:${C_RESET} ${expected_slug}"
    fi
    print -r -- ""
    REPLY=""
  fi
}

# cmd_ls — List worktrees for a repository with status, health, and sync info
cmd_ls() {
  local repo="${1:-}"
  [[ -n "$repo" ]] || error_exit "INVALID_INPUT" "Usage: grove ls [--json] <repo>" 2

  validate_name "$repo" "repository"

  local git_dir; git_dir="$(git_dir_for "$repo")"
  ensure_bare_repo "$git_dir"
  load_repo_config "$git_dir"

  # Clear any stale cache and collect fresh statuses
  clear_git_cache
  collect_worktree_statuses "$git_dir"

  # Collect worktrees using the shared helper (single source of truth, and
  # detached-aware: detached worktrees arrive with the "(detached)" sentinel).
  local ls_worktrees=()
  collect_worktrees "$git_dir" ls_worktrees
  if (( ${#ls_worktrees[@]} == 0 )); then
    [[ "$JSON_OUTPUT" == true ]] && { format_json "[]"; return 0; }
    dim "No worktrees found."
    return 0
  fi

  local json_items=()

  # Render rows CONCURRENTLY. Each row is independent — its own git calls —
  # and walked serially a repo with fifteen worktrees read as a hang in the
  # desktop app rather than as slowness.
  #
  # parallel_collect replays both stdout and REPLY in INPUT order, so the text
  # table and the JSON array keep exactly the ordering the serial loop produced.
  # Row numbering comes from the input index, not from completion order.
  _ls_row_cb() {
    local wt_entry="$1" idx="$2"
    # _display_worktree normalises the "(detached)" sentinel itself; head is
    # resolved there when needed, so we pass an empty head.
    _display_worktree "$idx" "${wt_entry%%$'\0'*}" "${wt_entry#*$'\0'}" "" "$repo"
  }

  local -a _ls_rows=()
  parallel_collect _ls_row_cb ls_worktrees _ls_rows

  local _ls_row=""
  for _ls_row in "${_ls_rows[@]}"; do
    [[ -n "$_ls_row" ]] && json_items+=("$_ls_row")
  done

  if [[ "$JSON_OUTPUT" == true ]]; then
    format_json "[${(j:, :)json_items}]"
  fi
}

# Display a single status row for cmd_status (text or JSON)
#
# In JSON mode, sets REPLY to a JSON object string.
# In text mode, prints a formatted table row to stdout.
# Sets REPLY2 to a mismatch entry string if a mismatch is detected, or "" otherwise.
#
# Arguments:
#   $1 - worktree path
#   $2 - branch name
#   $3 - repository name
#   $4 - stale threshold (commits behind)
#   $5 - inactive days threshold
_display_status_row() {
  local p="$1" b="$2" repo="$3" stale_threshold="$4" inactive_days="$5"
  local base; base="$(worktree_base_for "$p")"

  local sha st state_icon state_color changes counts ahead behind
  local age age_days merged_icon sync_display is_stale is_inactive
  local status_unknown=false

  state_icon="●"
  state_color="$C_GREEN"
  is_stale=false
  is_inactive=false
  changes=0

  # Use cached status if available, fallback to direct git calls
  if has_cached_status "$p"; then
    # get_cached_status sets REPLY; calling it directly avoids a subshell each.
    get_cached_status "$p" sha >/dev/null; sha="$REPLY"
    get_cached_status "$p" ahead >/dev/null; ahead="$REPLY"
    get_cached_status "$p" behind >/dev/null; behind="$REPLY"
    get_cached_status "$p" changes >/dev/null; changes="$REPLY"
    st=""
    if (( changes > 0 )); then
      state_icon="◐ $changes"
      state_color="$C_YELLOW"
    fi
  else
    # Fallback to direct git calls
    sha="$(git -C "$p" rev-parse --short HEAD 2>/dev/null)" || sha="?"
    if ! st="$(git_status_bounded "$p" --porcelain 2>/dev/null)" && [[ -e "$p/.git" ]]; then
      status_unknown=true
      state_icon="?"
      state_color="$C_YELLOW"
    fi

    if [[ -n "$st" ]]; then
      changes="$(count_lines "$st")"
      state_icon="◐ $changes"
      state_color="$C_YELLOW"
    fi

    # Same measure as the cache: ahead/behind the branch's upstream.
    _worktree_status_record "$p" "" || REPLY=""
    local -a rec=("${(@s:|:)REPLY}")
    ahead="${rec[3]:-$GROVE_UNKNOWN}"
    behind="${rec[4]:-$GROVE_UNKNOWN}"
  fi

  # Check for mismatch
  REPLY2=""
  local match_result expected_slug
  match_result="$(check_branch_directory_match "$p" "$b" "$repo")"
  if [[ "$match_result" == mismatch\|* ]]; then
    expected_slug="${match_result#mismatch|}"
    REPLY2="${p:t}|$b|$expected_slug"
  fi

  # Check if stale: commits behind the BASE branch (as `ls` and `health`
  # measure it), not behind the upstream shown in the sync column — a pushed
  # branch is usually level with its upstream however far behind base it is.
  # Never feed the unknown sentinel ("?") into arithmetic.
  local base_behind; base_behind="$(get_commits_behind "$p" "$base")"
  [[ "$base_behind" == "$GROVE_UNKNOWN" ]] && is_stale=null
  if [[ "$base_behind" != "$GROVE_UNKNOWN" ]] && (( base_behind > stale_threshold )); then
    is_stale=true
    sync_display="${C_RED}↑$ahead ↓$behind${C_RESET}"
  else
    sync_display="↑$ahead ↓$behind"
  fi

  # Get age
  age="$(get_last_commit_age "$p")"
  age_days="$(get_commit_age_days "$p")"
  if (( age_days > inactive_days )); then
    is_inactive=true
  fi

  # Check if merged (cache result for reuse in JSON output)
  local merged=false merged_rc=0
  is_branch_merged "$p" "$base" || merged_rc=$?
  if (( merged_rc == 0 )); then
    merged=true
    merged_icon="${C_DIM}✓${C_RESET}"
  elif (( merged_rc == 2 )); then
    # A failed comparison stays unknown in JSON as well as in text.
    merged=null
    merged_icon="${C_DIM}?${C_RESET}"
  else
    merged_icon="${C_DIM}-${C_RESET}"
  fi

  # Apply row colouring for stale/inactive
  local branch_display="${b:0:26}"
  local age_display="$age"
  if [[ "$is_stale" == true ]]; then
    branch_display="${C_RED}${b:0:26}${C_RESET}"
    state_color="$C_RED"
  elif [[ "$is_inactive" == true ]]; then
    age_display="${C_YELLOW}$age${C_RESET}"
  fi

  if [[ "$JSON_OUTPUT" == true ]]; then
    local dirty=false
    (( ${changes:-0} > 0 )) && dirty=true
    [[ "$status_unknown" == true ]] && dirty=true
    # Map the unknown sentinel ("?") to JSON null; a bare ? is invalid JSON.
    local ahead_json="$ahead" behind_json="$behind"
    [[ "$ahead_json" == "$GROVE_UNKNOWN" ]] && ahead_json="null"
    [[ "$behind_json" == "$GROVE_UNKNOWN" ]] && behind_json="null"
    json_escape "$b"; local _je_b="$REPLY"
    json_escape "$p"; local _je_p="$REPLY"
    json_escape "$sha"; local _je_sha="$REPLY"
    REPLY="{\"branch\": \"$_je_b\", \"path\": \"$_je_p\", \"sha\": \"$_je_sha\", \"dirty\": $dirty, \"changes\": ${changes:-0}, \"ahead\": $ahead_json, \"behind\": $behind_json, \"stale\": $is_stale, \"age\": \"$age\", \"age_days\": $age_days, \"merged\": $merged}"
  else
    printf "  %-28s ${state_color}%-10s${C_RESET} %-14s %-6s %-7s ${C_DIM}%-10s${C_RESET}\n" \
      "$branch_display" "$state_icon" "$sync_display" "$age_display" "$merged_icon" "$sha"
    REPLY=""
  fi
}

# cmd_status — Show compact status table for all worktrees in a repository
cmd_status() {
  local repo="${1:-}"
  local stale_threshold="$GROVE_STALE_THRESHOLD"
  local inactive_days=30

  [[ -n "$repo" ]] || error_exit "INVALID_INPUT" "Usage: grove status <repo>" 2

  validate_name "$repo" "repository"

  local git_dir
  git_dir="$(git_dir_for "$repo")"
  ensure_bare_repo "$git_dir"
  # Per-repo DEFAULT_BASE / GROVE_STALE_THRESHOLD overrides apply here too.
  load_repo_config "$git_dir"
  stale_threshold="$GROVE_STALE_THRESHOLD"

  [[ "$JSON_OUTPUT" != true ]] && info "Fetching latest..."
  if ! cached_fetch "$git_dir" --all --prune --quiet; then
    # Non-fatal: a failed fetch (e.g. offline) should still show local state
    [[ "$JSON_OUTPUT" == true ]] || warn "Could not fetch latest - showing local state"
  fi

  # Clear any stale cache and collect fresh statuses
  clear_git_cache
  collect_worktree_statuses "$git_dir"

  # Collect worktrees using shared helper
  local status_worktrees=()
  collect_worktrees "$git_dir" status_worktrees
  if (( ${#status_worktrees[@]} == 0 )); then
    [[ "$JSON_OUTPUT" == true ]] && { format_json "[]"; return 0; }
    dim "No worktrees found."
    return 0
  fi

  # JSON output mode
  local json_items=()

  if [[ "$JSON_OUTPUT" != true ]]; then
    print -r -- ""
    print -r -- "${C_BOLD}Worktree Status: ${C_CYAN}$repo${C_RESET}"
    print -r -- ""
    printf "  ${C_DIM}%-28s %-10s %-14s %-6s %-7s %-10s${C_RESET}\n" "BRANCH" "STATE" "SYNC" "AGE" "MERGED" "SHA"
    print -r -- "  ${C_DIM}$(printf '%.0s─' {1..83})${C_RESET}"
  fi

  local wt_path="" branch=""
  local mismatches=()

  local wt_entry
  for wt_entry in "${status_worktrees[@]}"; do
    wt_path="${wt_entry%%$'\0'*}"
    branch="${wt_entry#*$'\0'}"
    _display_status_row "$wt_path" "$branch" "$repo" "$stale_threshold" "$inactive_days"
    [[ -n "$REPLY" ]] && json_items+=("$REPLY")
    [[ -n "$REPLY2" ]] && mismatches+=("$REPLY2")
  done

  # JSON output
  if [[ "$JSON_OUTPUT" == true ]]; then
    format_json "[${(j:, :)json_items}]"
    return 0
  fi

  # Show mismatch warnings
  if (( ${#mismatches[@]} > 0 )); then
    print -r -- ""
    print -r -- "${C_RED}${C_BOLD}Branch/Directory Mismatches Detected:${C_RESET}"
    for m in "${mismatches[@]}"; do
      local dir="${m%%|*}"
      local rest="${m#*|}"
      local actual_branch="${rest%%|*}"
      local expected_slug="${rest#*|}"
      print -r -- "  ${C_YELLOW}$dir${C_RESET}"
      print -r -- "    ${C_DIM}Current branch:${C_RESET}  ${C_MAGENTA}$actual_branch${C_RESET}"
      print -r -- "    ${C_DIM}Expected dir:${C_RESET}    ${expected_slug}"
      print -r -- "    ${C_DIM}Fix:${C_RESET} Checkout correct branch or recreate worktree"
    done
  fi

  print -r -- ""
}

# cmd_repos — List all repositories managed by grove
#
# Globals:
#   JSON_OUTPUT - when true, outputs JSON array of repo objects
#
# Returns:
#   0 on success
cmd_repos() {
  local repos; repos="$(list_repos)"

  if [[ -z "$repos" ]]; then
    [[ "$JSON_OUTPUT" == true ]] && { format_json "[]"; return 0; }
    dim "No repositories found in $HERD_ROOT"
    return 0
  fi

  # Declare loop variables outside loops to avoid zsh re-declaration output
  local wt_list wt_count _je_repo

  if [[ "$JSON_OUTPUT" == true ]]; then
    local json_items=()
    while IFS= read -r repo; do
      wt_list="$(list_worktree_branches "$repo")"
      wt_count="$(count_lines "$wt_list")"
      json_escape "$repo"; _je_repo="$REPLY"
      json_items+=("{\"name\": \"$_je_repo\", \"worktrees\": $wt_count}")
    done <<< "$repos"
    format_json "[${(j:, :)json_items}]"
  else
    print -r -- ""
    print -r -- "${C_BOLD}Repositories in ${C_CYAN}$HERD_ROOT${C_RESET}"
    print -r -- ""
    while IFS= read -r repo; do
      wt_list="$(list_worktree_branches "$repo")"
      wt_count="$(count_lines "$wt_list")"
      print -r -- "  ${C_GREEN}$repo${C_RESET} ${C_DIM}($wt_count worktrees)${C_RESET}"
    done <<< "$repos"
    print -r -- ""
  fi
}

# cmd_branches — List available branches for a repository (local and remote)
#
# Used by the grove-app Tauri desktop GUI for branch picker. Builds
# O(1) worktree lookup maps to efficiently mark which branches have
# active worktrees.
#
# Arguments:
#   $1 - repository name
#
# Globals:
#   JSON_OUTPUT - when true, outputs JSON with branch details
#
# Returns:
#   0 on success
cmd_branches() {
  local repo="${1:-}"
  [[ -n "$repo" ]] || error_exit "INVALID_INPUT" "Usage: grove branches <repo>" 2
  validate_name "$repo" "repository"

  local git_dir; git_dir="$(git_dir_for "$repo")"
  ensure_bare_repo "$git_dir"

  # Fetch latest branches if not in quiet mode
  if [[ "$QUIET" != true && "$JSON_OUTPUT" != true ]]; then
    info "Fetching latest branches..."
  fi
  # Cached: the desktop app's branch picker calls this often, and a network
  # fetch on every call made it slow. --refresh / --no-cache still force one.
  cached_fetch "$git_dir" --all --prune --quiet 2>/dev/null || true

  # Build associative arrays for O(1) worktree lookups, using the shared helper
  # as the single source of truth (detached-aware).
  typeset -A worktree_by_branch    # branch -> path
  typeset -A has_worktree_map      # branch -> 1

  local br_worktrees=()
  collect_worktrees "$git_dir" br_worktrees

  local current_path="" current_branch="" wt_entry
  for wt_entry in "${br_worktrees[@]}"; do
    current_path="${wt_entry%%$'\0'*}"
    current_branch="${wt_entry#*$'\0'}"
    # Detached worktrees claim no branch — skip the "(detached)" sentinel so it
    # never shadows a real branch in the listing below.
    [[ "$current_branch" == "$GROVE_DETACHED_BRANCH" ]] && continue
    if [[ -n "$current_branch" && -n "$current_path" ]]; then
      has_worktree_map[$current_branch]=1
      worktree_by_branch[$current_branch]="$current_path"
    fi
  done

  # Collect all branches (local + remote)
  local branches=()

  # Build associative array for local branches (for O(1) lookup when processing remotes)
  typeset -A local_branches_map upstream_gone existing_refs
  local ref upstream
  while IFS= read -r ref; do
    [[ -n "$ref" ]] && existing_refs[$ref]=1
  done < <(git --git-dir="$git_dir" for-each-ref --format='%(refname)' refs/heads refs/remotes)

  # Declare loop variables outside loops to avoid zsh re-declaration output
  local has_worktree wt_path_for_branch sha last_commit ref_line branch

  # One for-each-ref per namespace yields name, short SHA and commit time
  # together (tab-separated; a ref name cannot contain a tab). This replaced
  # a rev-parse and a log per branch.
  local ref_format='%(refname)%09%(objectname:short)%09%(committerdate:unix)'

  # Local branches
  while IFS= read -r ref_line; do
    [[ -n "$ref_line" ]] || continue
    branch="${${ref_line%%$'\t'*}#refs/heads/}"

    # Reset state-carrying variables to prevent bleed between iterations
    has_worktree=false
    wt_path_for_branch=""
    sha=""
    last_commit=""

    upstream="${ref_line##*$'\t'}"
    ref_line="${ref_line%$'\t'*}"
    if [[ -n "$upstream" && -z "${existing_refs[$upstream]:-}" ]]; then
      upstream_gone[$branch]=true
    fi

    # Record this as a local branch for later lookup
    local_branches_map[$branch]=1

    # O(1) worktree lookup
    if [[ -n "${has_worktree_map[$branch]:-}" ]]; then
      has_worktree=true
      wt_path_for_branch="${worktree_by_branch[$branch]}"
    fi

    sha="${${ref_line#*$'\t'}%%$'\t'*}"
    last_commit="${ref_line##*$'\t'}"
    [[ "$last_commit" =~ ^[0-9]+$ ]] || last_commit=""

    branches+=("local"$'\0'"$branch"$'\0'"$has_worktree"$'\0'"$wt_path_for_branch"$'\0'"$sha"$'\0'"$last_commit")
  done < <(git --git-dir="$git_dir" for-each-ref --format="${ref_format}%09%(upstream)" refs/heads 2>/dev/null)

  # Remote branches (that don't have local tracking)
  while IFS= read -r ref_line; do
    [[ -n "$ref_line" ]] || continue
    branch="${${ref_line%%$'\t'*}#refs/remotes/origin/}"

    # Skip HEAD
    [[ "$branch" == "HEAD" ]] && continue

    # O(1) check if we already have this as a local branch
    [[ -n "${local_branches_map[$branch]:-}" ]] && continue

    # Reset state-carrying variables to prevent bleed between iterations
    has_worktree=false
    wt_path_for_branch=""
    sha=""
    last_commit=""

    # O(1) worktree lookup
    if [[ -n "${has_worktree_map[$branch]:-}" ]]; then
      has_worktree=true
      wt_path_for_branch="${worktree_by_branch[$branch]}"
    fi

    sha="${${ref_line#*$'\t'}%%$'\t'*}"
    last_commit="${ref_line##*$'\t'}"
    [[ "$last_commit" =~ ^[0-9]+$ ]] || last_commit=""

    branches+=("remote"$'\0'"$branch"$'\0'"$has_worktree"$'\0'"$wt_path_for_branch"$'\0'"$sha"$'\0'"$last_commit")
  done < <(git --git-dir="$git_dir" for-each-ref --format="$ref_format" refs/remotes/origin 2>/dev/null)

  # JSON output
  if [[ "$JSON_OUTPUT" == true ]]; then
    json_escape "$repo"; local _je_repo="$REPLY"
    local json="{"
    json+="\"repo\": \"$_je_repo\", "
    json+="\"branches\": ["

    # Declare loop variables outside to avoid zsh re-declaration output
    local first=true type rest name has_wt wt_path _je_name _je_wt _je_sha
    for entry in "${branches[@]}"; do
      type="${entry%%$'\0'*}"
      rest="${entry#*$'\0'}"
      name="${rest%%$'\0'*}"
      rest="${rest#*$'\0'}"
      has_wt="${rest%%$'\0'*}"
      rest="${rest#*$'\0'}"
      wt_path="${rest%%$'\0'*}"
      rest="${rest#*$'\0'}"
      sha="${rest%%$'\0'*}"
      last_commit="${rest#*$'\0'}"

      [[ "$first" == true ]] || json+=", "
      json_escape "$name"; _je_name="$REPLY"
      json+="{"
      json+="\"name\": \"$_je_name\", "
      json+="\"type\": \"$type\", "
      json+="\"has_worktree\": $has_wt, "
      json+="\"upstream_gone\": ${upstream_gone[$name]:-false}, "
      if [[ "$has_wt" == true ]]; then
        json_escape "$wt_path"; _je_wt="$REPLY"
        json+="\"worktree_path\": \"$_je_wt\", "
      else
        json+="\"worktree_path\": null, "
      fi
      json_escape "$sha"; _je_sha="$REPLY"
      json+="\"sha\": \"$_je_sha\", "
      json+="\"last_commit_at\": ${last_commit:-null}"
      json+="}"
      first=false
    done

    json+="]}"
    format_json "$json"
    return 0
  fi

  # Text output
  print -r -- ""
  print -r -- "${C_BOLD}Branches: ${C_CYAN}$repo${C_RESET}"
  print -r -- ""
  printf "  ${C_DIM}%-40s %-8s %-10s %s${C_RESET}\n" "BRANCH" "TYPE" "WORKTREE" "SHA"
  print -r -- "  ${C_DIM}$(printf '%.0s─' {1..70})${C_RESET}"

  for entry in "${branches[@]}"; do
    local type="${entry%%$'\0'*}"
    local rest="${entry#*$'\0'}"
    local name="${rest%%$'\0'*}"
    rest="${rest#*$'\0'}"
    local has_wt="${rest%%$'\0'*}"
    rest="${rest#*$'\0'}"
    local wt_path="${rest%%$'\0'*}"
    rest="${rest#*$'\0'}"
    local sha="${rest%%$'\0'*}"

    local name_display="${name:0:38}"
    local type_display="$type"
    local wt_display="—"

    if [[ "$has_wt" == true ]]; then
      wt_display="${C_GREEN}✓${C_RESET}"
    fi

    if [[ "$type" == "local" ]]; then
      type_display="${C_GREEN}local${C_RESET}"
    else
      type_display="${C_DIM}remote${C_RESET}"
    fi

    printf "  %-40s %-8s %-10s ${C_DIM}%s${C_RESET}\n" \
      "${C_MAGENTA}$name_display${C_RESET}" "$type_display" "$wt_display" "$sha"
  done

  print -r -- ""
  print -r -- "  ${C_DIM}Total: ${#branches[@]} branches${C_RESET}"
  print -r -- ""
}

# cmd_report — Generate a markdown report for a repository's worktrees
#
# Arguments:
#   $1 - repository name
#   $2 - (optional) "--output"
#   $3 - (optional) output file path
#
# Returns:
#   0 on success, prints report to stdout or writes to file
cmd_report() {
  local repo="${1:-}"
  [[ -n "$repo" ]] || error_exit "INVALID_INPUT" "Usage: grove report <repo> [--output <file>]" 2
  validate_name "$repo" "repository"

  local git_dir; git_dir="$(git_dir_for "$repo")"
  ensure_bare_repo "$git_dir"

  local output_file=""
  if [[ "${2:-}" == "--output" && -n "${3:-}" ]]; then
    output_file="$3"
  fi

  # Generate markdown report.
  # Build with REAL newlines ($'\n') so `print -r --` (which does NOT interpret
  # backslash escapes) emits a multi-line report to both stdout and --output.
  local nl=$'\n'
  local report=""
  report+="# Worktree Report: $repo$nl$nl"
  report+="Generated: $(date '+%Y-%m-%d %H:%M:%S')$nl$nl"

  # Collect worktrees via the shared helper (single source of truth, and
  # detached-aware). Bare-repo entries are already filtered by the helper.
  local report_worktrees=()
  collect_worktrees "$git_dir" report_worktrees
  if (( ${#report_worktrees[@]} == 0 )); then
    dim "No worktrees found."
    return 0
  fi

  # Single pass - collect stats and table rows simultaneously
  local total=0 clean=0 dirty=0
  local table_rows=()
  local wt_path="" branch="" branch_label=""
  # Declare loop variables outside to avoid zsh re-declaration output
  local status_st status_count status_icon ahead behind upstream last_commit wt_entry

  for wt_entry in "${report_worktrees[@]}"; do
    wt_path="${wt_entry%%$'\0'*}"
    branch="${wt_entry#*$'\0'}"

    total=$((total + 1))

    # Render the detached sentinel as a plain label so the worktree stays visible.
    branch_label="$branch"
    [[ "$branch" == "$GROVE_DETACHED_BRANCH" ]] && branch_label="(detached)"

    status_st="$(git -C "$wt_path" status --porcelain 2>/dev/null)"
    status_count="$(count_lines "$status_st")"
    status_icon="clean"
    if (( status_count > 0 )); then
      status_icon="$status_count changes"
      dirty=$((dirty + 1))
    else
      clean=$((clean + 1))
    fi

    ahead=0
    behind=0
    upstream="$(git -C "$wt_path" rev-parse --abbrev-ref '@{upstream}' 2>/dev/null)" || upstream=""
    if [[ -n "$upstream" ]]; then
      ahead="$(git -C "$wt_path" rev-list --count '@{upstream}'..HEAD 2>/dev/null)" || ahead=0
      behind="$(git -C "$wt_path" rev-list --count HEAD..'@{upstream}' 2>/dev/null)" || behind=0
    fi

    last_commit="$(git -C "$wt_path" log -1 --format='%s' 2>/dev/null)" || last_commit=""
    # Truncate to 40 chars using pure Zsh
    if (( ${#last_commit} > 40 )); then
      last_commit="${last_commit:0:40}..."
    fi

    table_rows+=("| \`$branch_label\` | $status_icon | $ahead | $behind | $last_commit |")
  done

  report+="## Summary$nl$nl"
  report+="| Metric | Count |$nl"
  report+="|--------|-------|$nl"
  report+="| Total worktrees | $total |$nl"
  report+="| Clean | $clean |$nl"
  report+="| With changes | $dirty |$nl$nl"

  report+="## Worktrees$nl$nl"
  report+="| Branch | Status | Ahead | Behind | Last Commit |$nl"
  report+="|--------|--------|-------|--------|-------------|$nl"

  local row
  for row in "${table_rows[@]}"; do
    report+="$row$nl"
  done

  report+="$nl## Hooks Available$nl$nl"
  if [[ -d "$GROVE_HOOKS_DIR" ]]; then
    for hook_type in pre-add post-add pre-rm post-rm post-pull post-sync; do
      if [[ -x "$GROVE_HOOKS_DIR/$hook_type" ]] || [[ -d "$GROVE_HOOKS_DIR/${hook_type}.d" ]]; then
        report+="- \`$hook_type\` (enabled)$nl"
      else
        report+="- \`$hook_type\` (not configured)$nl"
      fi
    done
  else
    report+="No hooks directory found at \`$GROVE_HOOKS_DIR\`$nl"
  fi

  # Output report
  if [[ -n "$output_file" ]]; then
    print -r -- "$report" > "$output_file"
    ok "Report saved to: $output_file"
  else
    print -r -- "$report"
  fi
}

# Calculate health score for a worktree on an A-F grade scale
#
# Scoring deductions (max 100):
#   - Commits behind base: up to -30 (>50 behind: -30, >20: -20, >5: -10)
#   - Uncommitted changes: up to -20 (>20 changes: -20, >5: -10, else: -5)
#   - Days since last commit: up to -25 (>60d: -25, >30d: -15, >14d: -5)
#   - Unmerged into base: -10
#   - Untracked files >10: -5
#
# Arguments:
#   $1 - worktree path
#
# Output:
#   Prints "grade|score|issue1,issue2,..." to stdout
#   e.g. "B|82|behind:12,changes:3"
calculate_health_score() {
  local wt_path="$1"
  local base; base="$(worktree_base_for "$wt_path")"
  local score=100 known=true
  local issues=()

  # Check commits behind the base (max -30 points). "?" (base unresolved)
  # scores nothing rather than reaching arithmetic.
  local behind; behind="$(get_commits_behind "$wt_path" "$base")"
  if [[ ! "$behind" =~ ^[0-9]+$ ]]; then known=false; issues+=(behind-unknown); behind=0; fi
  if (( behind > 50 )); then
    score=$((score - 30))
    issues+=("behind:$behind")
  elif (( behind > 20 )); then
    score=$((score - 20))
    issues+=("behind:$behind")
  elif (( behind > 5 )); then
    score=$((score - 10))
    issues+=("behind:$behind")
  fi

  # Check uncommitted changes (max -20 points). The status cache already
  # holds the counts; only run git status when it does not.
  local changes=0 untracked=0 st=""
  if get_cached_status "$wt_path" changes >/dev/null; then
    changes="$REPLY"
    get_cached_status "$wt_path" untracked >/dev/null; untracked="$REPLY"
  else
    st="$(git_status_bounded "$wt_path" --porcelain 2>/dev/null)" || { st=""; known=false; issues+=(status-unknown); }
    if [[ -n "$st" ]]; then
      changes="$(count_lines "$st")"
      untracked="$(count_matching "$st" '\?\?*')"
    fi
  fi
  if (( changes > 0 )); then
    if (( changes > 20 )); then
      score=$((score - 20))
      issues+=("changes:$changes")
    elif (( changes > 5 )); then
      score=$((score - 10))
      issues+=("changes:$changes")
    else
      score=$((score - 5))
      issues+=("changes:$changes")
    fi
  fi

  # Check days since last commit (max -25 points)
  local age_days; age_days="$(get_commit_age_days "$wt_path")"
  if (( age_days > 60 )); then
    score=$((score - 25))
    issues+=("age:${age_days}d")
  elif (( age_days > 30 )); then
    score=$((score - 15))
    issues+=("age:${age_days}d")
  elif (( age_days > 14 )); then
    score=$((score - 5))
    issues+=("age:${age_days}d")
  fi

  # Check merge status (max -10 points). Return 2 means the base ref does not
  # resolve, so merge status is unknown: flag it without the unmerged penalty.
  local merged_rc=0
  is_branch_merged "$wt_path" "$base" || merged_rc=$?
  if (( merged_rc == 1 )); then
    score=$((score - 10))
    issues+=("unmerged")
  elif (( merged_rc == 2 )); then
    issues+=("merge-unknown")
    known=false
  fi

  # Check untracked files (max -5 points)
  if (( untracked > 10 )); then
    score=$((score - 5))
    issues+=("untracked:$untracked")
  fi

  # Ensure score is between 0-100
  (( score < 0 )) && score=0
  (( score > 100 )) && score=100

  # Calculate grade
  score_to_grade "$score"
  local grade="$REPLY"
  if [[ "$known" != true ]]; then grade="?"; score=0; fi

  print -r -- "$grade|$score|${(j:,:)issues}"
}

# Convert a numeric score (0-100) to a letter grade
# Sets REPLY to one of: A, B, C, D, F
score_to_grade() {
  local score="$1"
  if (( score >= 90 )); then
    REPLY="A"
  elif (( score >= 80 )); then
    REPLY="B"
  elif (( score >= 70 )); then
    REPLY="C"
  elif (( score >= 60 )); then
    REPLY="D"
  else
    REPLY="F"
  fi
}

# Format health grade with colour - sets REPLY
format_grade() {
  local grade="$1"
  case "$grade" in
    A|B) REPLY="${C_GREEN}$grade${C_RESET}" ;;
    C|D) REPLY="${C_YELLOW}$grade${C_RESET}" ;;
    F)   REPLY="${C_RED}$grade${C_RESET}" ;;
    *)   REPLY="$grade" ;;
  esac
}

# Format health indicator as coloured dot - sets REPLY
format_health_indicator() {
  local grade="$1"
  case "$grade" in
    A|B) REPLY="${C_GREEN}●${C_RESET}" ;;
    C|D) REPLY="${C_YELLOW}●${C_RESET}" ;;
    F)   REPLY="${C_RED}●${C_RESET}" ;;
    *)   REPLY="${C_DIM}○${C_RESET}" ;;
  esac
}

# cmd_health — Run health check on all worktrees in a repository
#
# Aggregates individual worktree health scores into an overall grade,
# checks for stale references, orphaned databases, missing .env files,
# and branch/directory mismatches.
#
# Arguments:
#   $1 - repository name
#
# Globals:
#   JSON_OUTPUT - when true, outputs JSON health report
#
# Returns:
#   0 on success
cmd_health() {
  local repo="${1:-}"
  [[ -n "$repo" ]] || error_exit "INVALID_INPUT" "Usage: grove health <repo>" 2
  validate_name "$repo" "repository"

  local git_dir; git_dir="$(git_dir_for "$repo")"
  ensure_bare_repo "$git_dir"
  load_repo_config "$git_dir"

  # Collect worktrees once for reuse across all health checks, and gather
  # their statuses in parallel so each health score reads from the cache.
  local health_worktrees=()
  collect_worktrees "$git_dir" health_worktrees
  clear_git_cache
  collect_worktree_statuses "$git_dir"

  local wt_path="" branch=""
  local total_score=0 wt_count=0 scored_count=0
  local healthy_count=0 warning_count=0 critical_count=0 unknown_count=0

  # Collect worktree health data
  local worktree_health=()
  local all_issues=()
  # Declare loop variables outside the loop to avoid zsh re-declaration issues
  local result grade rest score issues severity issue wt_entry

  for wt_entry in "${health_worktrees[@]}"; do
    wt_path="${wt_entry%%$'\0'*}"
    branch="${wt_entry#*$'\0'}"
    [[ -d "$wt_path" ]] || continue

    result="$(calculate_health_score "$wt_path")"
    grade="${result%%|*}"
    rest="${result#*|}"
    score="${rest%%|*}"
    issues="${rest#*|}"

    wt_count=$((wt_count + 1))
    # An unknown comparison has no real score to average.
    if [[ "$grade" != "?" ]]; then
      total_score=$((total_score + score))
      scored_count=$((scored_count + 1))
    fi

    # Categorise health
    if [[ "$grade" == "?" ]]; then
      unknown_count=$((unknown_count + 1))
      warning_count=$((warning_count + 1))
    elif (( score >= 80 )); then
      healthy_count=$((healthy_count + 1))
    elif (( score >= 60 )); then
      warning_count=$((warning_count + 1))
    else
      critical_count=$((critical_count + 1))
    fi

    worktree_health+=("$wt_path"$'\0'"$branch"$'\0'"$grade"$'\0'"$score"$'\0'"$issues")

    # Collect issues for JSON output
    if [[ -n "$issues" && "$issues" != "" ]]; then
      severity="warning"
      [[ "$grade" != "?" ]] && (( score < 60 )) && severity="critical"
      # zsh does not word-split unquoted parameters; split explicitly on commas
      for issue in ${(s:,:)issues}; do
        all_issues+=("$wt_path"$'\0'"$severity"$'\0'"$branch"$'\0'"$issue")
      done
    fi
  done

  # Calculate overall grade
  local avg_score=0 avg_grade="?"
  if (( scored_count > 0 )); then
    avg_score=$((total_score / scored_count))
    score_to_grade "$avg_score"
    avg_grade="$REPLY"
    (( unknown_count == 0 )) || avg_grade="?"
  fi

  # JSON output
  if [[ "$JSON_OUTPUT" == true ]]; then
    local json="{"
    json_escape "$repo"; local _je_repo="$REPLY"
    json+="\"repo\": \"$_je_repo\", "
    json+="\"overall_grade\": \"$avg_grade\", "
    json+="\"overall_score\": $avg_score, "
    local score_json="$avg_score"
    [[ "$avg_grade" == "?" ]] && score_json=null
    json+="\"score\": $score_json, "
    json+="\"worktree_count\": $wt_count, "

    # Summary counts
    json+="\"summary\": {"
    json+="\"healthy\": $healthy_count, "
    json+="\"warning\": $warning_count, "
    json+="\"critical\": $critical_count"
    json+="}, "

    # Issues array
    json+="\"issues\": ["
    local first_issue=true
    for issue_entry in "${all_issues[@]}"; do
      local issue_path="${issue_entry%%$'\0'*}"
      issue_entry="${issue_entry#*$'\0'}"
      local severity="${issue_entry%%$'\0'*}"
      local rest="${issue_entry#*$'\0'}"
      local wt_branch="${rest%%$'\0'*}"
      local message="${rest#*$'\0'}"

      [[ "$first_issue" == true ]] || json+=", "
      json_escape "$wt_branch"; local _je_wt="$REPLY"
      json_escape "$message"; local _je_msg="$REPLY"
      json_escape "$issue_path"; local issue_path_json="$REPLY"
      json+="{\"path\": \"$issue_path_json\", \"severity\": \"$severity\", \"worktree\": \"$_je_wt\", \"message\": \"$_je_msg\"}"
      first_issue=false
    done
    json+="], "

    # Worktrees array
    json+="\"worktrees\": ["
    local first_wt=true
    for wt_entry in "${worktree_health[@]}"; do
      local health_path="${wt_entry%%$'\0'*}"
      wt_entry="${wt_entry#*$'\0'}"
      local wt_branch="${wt_entry%%$'\0'*}"
      local rest="${wt_entry#*$'\0'}"
      local wt_grade="${rest%%$'\0'*}"
      rest="${rest#*$'\0'}"
      local wt_score="${rest%%$'\0'*}"
      local wt_issues="${rest#*$'\0'}"

      [[ "$first_wt" == true ]] || json+=", "
      json_escape "$wt_branch"; local _je_wt2="$REPLY"
      json_escape "$health_path"; local health_path_json="$REPLY"
      json+="{\"path\": \"$health_path_json\", \"branch\": \"$_je_wt2\", \"grade\": \"$wt_grade\", \"score\": $wt_score, \"issues\": ["

      # Convert issues to array
      local first_wt_issue=true
      if [[ -n "$wt_issues" ]]; then
        # zsh does not word-split unquoted parameters; split explicitly on commas
        for issue in ${(s:,:)wt_issues}; do
          [[ "$first_wt_issue" == true ]] || json+=", "
          json_escape "$issue"; json+="\"$REPLY\""
          first_wt_issue=false
        done
      fi
      json+="]}"
      first_wt=false
    done
    json+="]"

    json+="}"
    format_json "$json"
    return 0
  fi

  # Text output (original format)
  print -r -- ""
  print -r -- "${C_BOLD}Health Check: ${C_CYAN}$repo${C_RESET}"
  print -r -- ""

  # Show health scores for all worktrees
  print -r -- "${C_BOLD}Worktree Health Scores${C_RESET}"
  print -r -- ""
  printf "  ${C_DIM}%-5s %-30s %-6s %s${C_RESET}\n" "GRADE" "BRANCH" "SCORE" "ISSUES"
  print -r -- "  ${C_DIM}$(printf '%.0s─' {1..70})${C_RESET}"

  for wt_entry in "${worktree_health[@]}"; do
    local health_path="${wt_entry%%$'\0'*}"
    wt_entry="${wt_entry#*$'\0'}"
    local wt_branch="${wt_entry%%$'\0'*}"
    local rest="${wt_entry#*$'\0'}"
    local wt_grade="${rest%%$'\0'*}"
    rest="${rest#*$'\0'}"
    local wt_score="${rest%%$'\0'*}"
    local wt_issues="${rest#*$'\0'}"

    format_grade "$wt_grade"
    local grade_colored="$REPLY"
    local branch_display="${wt_branch:0:28}"
    local issues_display="${wt_issues//,/ }"

    printf "  %-5s %-30s %-6s ${C_DIM}%s${C_RESET}\n" \
      "$grade_colored" "$branch_display" "$wt_score" "$issues_display"
  done

  if (( wt_count > 0 )); then
    format_grade "$avg_grade"
    print -r -- ""
    if [[ "$avg_grade" == "?" ]]; then
      print -r -- "  ${C_BOLD}Average:${C_RESET} unknown"
    else
      print -r -- "  ${C_BOLD}Average:${C_RESET} $REPLY (${avg_score}/100)"
    fi
  fi
  print -r -- ""

  local issues=0 warnings=0

  # Check for stale worktrees (directories that no longer exist)
  print -r -- "${C_BOLD}Stale Worktrees${C_RESET}"
  local stale_paths=()
  local _stale_line="" _stale_wt_path=""
  local _stale_output=""
  _stale_output="$(git --git-dir="$git_dir" worktree list --porcelain 2>/dev/null)" || _stale_output=""
  while IFS= read -r _stale_line; do
    if [[ "$_stale_line" == "worktree "* ]]; then
      _stale_wt_path="${_stale_line#worktree }"
    elif [[ -z "$_stale_line" ]]; then
      if [[ -n "$_stale_wt_path" && "$_stale_wt_path" != *.git && ! -d "$_stale_wt_path" ]]; then
        stale_paths+=("$_stale_wt_path")
      fi
      _stale_wt_path=""
    fi
  done <<< "$_stale_output"
  # Handle last entry
  if [[ -n "$_stale_wt_path" && "$_stale_wt_path" != *.git && ! -d "$_stale_wt_path" ]]; then
    stale_paths+=("$_stale_wt_path")
  fi
  if (( ${#stale_paths[@]} > 0 )); then
    warn "Found stale worktree references:"
    local _sp
    for _sp in "${stale_paths[@]}"; do
      print -r -- "  ${C_RED}x${C_RESET} $_sp"
    done
    issues=$((issues + ${#stale_paths[@]}))
    dim "  Fix: grove prune $repo"
  else
    ok "No stale worktrees"
  fi
  print -r -- ""

  # Check for orphaned databases
  print -r -- "${C_BOLD}Database Health${C_RESET}"
  if command -v mysql >/dev/null 2>&1; then
    # Use MYSQL_PWD env var instead of -p flag to avoid password exposure in ps
    local mysql_cmd=(mysql -h "$DB_HOST" -P "$DB_PORT" -u "$DB_USER" -N -B)

    local dbs; dbs="$(MYSQL_PWD="${DB_PASSWORD:-}" "${mysql_cmd[@]}" -e "SHOW DATABASES LIKE '${repo}__%'" 2>/dev/null)" || dbs=""

    if [[ -n "$dbs" ]]; then
      local orphaned=0
      local db found wt_db hw_branch
      while read -r db; do
        found=false
        # Reuse already-collected worktrees instead of calling git worktree list per database
        for wt_entry in "${health_worktrees[@]}"; do
          hw_branch="${wt_entry#*$'\0'}"
          wt_db="$(db_name_for "$repo" "$hw_branch" "${wt_entry%%$'\0'*}")" || {
            warn "Database identity unknown for $hw_branch"
            found=true
            break
          }
          [[ "$wt_db" == "$db" ]] && found=true && break
        done

        if [[ "$found" == false ]]; then
          [[ $orphaned -eq 0 ]] && warn "Potentially orphaned databases:"
          print -r -- "  ${C_YELLOW}?${C_RESET} $db"
          orphaned=$((orphaned + 1))
        fi
      done <<< "$dbs"

      if [[ $orphaned -eq 0 ]]; then
        ok "No orphaned databases found"
      else
        warnings=$((warnings + orphaned))
        dim "  Verify and drop if not needed: mysql -e 'DROP DATABASE <name>'"
      fi
    else
      dim "  No databases found matching pattern ${repo}__*"
    fi
  else
    dim "  MySQL not available - skipping database checks"
  fi
  print -r -- ""

  # Check for missing .env files
  print -r -- "${C_BOLD}Environment Files${C_RESET}"
  local missing_env=0
  for wt_entry in "${health_worktrees[@]}"; do
    local env_path="${wt_entry%%$'\0'*}"
    if [[ -f "$env_path/.env.example" && ! -f "$env_path/.env" ]]; then
      [[ $missing_env -eq 0 ]] && warn "Worktrees missing .env file:"
      print -r -- "  ${C_YELLOW}!${C_RESET} ${env_path##*/}"
      missing_env=$((missing_env + 1))
    fi
  done
  if [[ $missing_env -eq 0 ]]; then
    ok "All worktrees have .env files"
  else
    warnings=$((warnings + missing_env))
    dim "  Fix: cd <worktree> && cp .env.example .env"
  fi
  print -r -- ""

  # Check for branch/directory mismatches
  print -r -- "${C_BOLD}Branch Consistency${C_RESET}"
  # check_worktree_mismatches prints the mismatches and sets GROVE_MISMATCH_COUNT.
  local mismatches=0
  check_worktree_mismatches "$git_dir"
  mismatches=$GROVE_MISMATCH_COUNT
  if [[ $mismatches -eq 0 ]]; then
    ok "All worktrees match their expected branches"
  else
    issues=$((issues + mismatches))
  fi
  print -r -- ""

  # Summary
  print -r -- "${C_BOLD}Summary${C_RESET}"
  if [[ $issues -eq 0 && $warnings -eq 0 ]]; then
    ok "No issues found - repository is healthy!"
  else
    [[ $issues -gt 0 ]] && warn "$issues issue(s) need attention"
    [[ $warnings -gt 0 ]] && dim "  $warnings warning(s) to review"
  fi
  print -r -- ""
}

# cmd_dashboard — Display a dashboard overview of all repositories and worktrees
#
# Shows per-repository health grades, dirty/stale counts, and up to
# 5 worktrees per repo with individual grades. Supports interactive
# mode via the INTERACTIVE global.
#
# Returns:
#   0 on success
cmd_dashboard() {
  # The dashboard is a box-drawing TUI and is NOT part of the documented JSON
  # data contract. Reject --json with a clear stderr error rather than emitting
  # the TUI as invalid JSON (which would break any consumer that parses stdout).
  if [[ "$JSON_OUTPUT" == true ]]; then
    print -r -- "${C_RED}✖ ERROR:${C_RESET} 'grove dashboard' does not support --json (use 'grove status/health/ls --json' instead)" >&2
    exit 2
  fi

  # Interactive mode
  if [[ "${INTERACTIVE:-false}" == true ]]; then
    interactive_dashboard
    return $?
  fi

  print -r -- ""
  print -r -- "${C_BOLD}╔════════════════════════════════════════════════════════════════════╗${C_RESET}"
  print -r -- "${C_BOLD}║                          grove Dashboard                           ║${C_RESET}"
  print -r -- "${C_BOLD}╚════════════════════════════════════════════════════════════════════╝${C_RESET}"
  print -r -- ""

  local total_repos=0
  local total_worktrees=0
  local total_dirty=0
  local total_stale=0

  # Declare loop-scoped variables BEFORE the loop to avoid zsh local re-declaration bug
  local repo_name wt_path branch
  local repo_wt_count repo_dirty repo_stale repo_grade_sum repo_scored
  local result grade rest score st age_days
  local avg_grade avg_score grade_colored
  local wt wt_branch wt_rest wt_grade wt_score wt_grade_colored
  local status_parts shown wt_entry

  # Collect data for all repos
  for git_dir in "$HERD_ROOT"/*.git(N); do
    [[ -d "$git_dir" ]] || continue
    repo_name="${${git_dir:t}%.git}"
    total_repos=$((total_repos + 1))

    # Collect worktrees using shared helper. Each repo is graded against its
    # own DEFAULT_BASE, and its statuses are gathered once, in parallel, so
    # the per-worktree health score below reads them from the cache.
    local dash_worktrees=()
    collect_worktrees "$git_dir" dash_worktrees
    load_repo_config "$git_dir"
    clear_git_cache
    collect_worktree_statuses "$git_dir"

    repo_wt_count=0
    repo_scored=0
    repo_dirty=0
    repo_stale=0
    repo_grade_sum=0

    # Collect worktree info for this repo
    local wt_info=()
    for wt_entry in "${dash_worktrees[@]}"; do
      wt_path="${wt_entry%%$'\0'*}"
      branch="${wt_entry#*$'\0'}"
      [[ -d "$wt_path" ]] || continue

      # Process this worktree entry
      repo_wt_count=$((repo_wt_count + 1))
      total_worktrees=$((total_worktrees + 1))

      # Get health score
      result="$(calculate_health_score "$wt_path")"
      grade="${result%%|*}"
      rest="${result#*|}"
      score="${rest%%|*}"
      if [[ "$grade" != "?" ]]; then
        repo_grade_sum=$((repo_grade_sum + score))
        repo_scored=$((repo_scored + 1))
      fi

      # Check dirty (cache first; git status only if the cache has no entry)
      if get_cached_status "$wt_path" dirty >/dev/null; then
        [[ "$REPLY" == dirty ]] && st=dirty || st=""
      else
        if ! st="$(git_status_bounded "$wt_path" --porcelain 2>/dev/null)" && [[ -e "$wt_path/.git" ]]; then st=unknown; fi
      fi
      if [[ -n "$st" ]]; then
        repo_dirty=$((repo_dirty + 1))
        total_dirty=$((total_dirty + 1))
      fi

      # Check stale
      age_days="$(get_commit_age_days "$wt_path")"
      if (( age_days > 30 )); then
        repo_stale=$((repo_stale + 1))
        total_stale=$((total_stale + 1))
      fi

      wt_info+=("$branch|$grade|$score")
    done

    # Calculate average grade for repo
    avg_grade="?"
    if (( repo_scored > 0 && repo_scored == repo_wt_count )); then
      avg_score=$((repo_grade_sum / repo_scored))
      score_to_grade "$avg_score"
      avg_grade="$REPLY"
    fi

    # Print repo summary
    format_grade "$avg_grade"
    grade_colored="$REPLY"
    print -r -- "${C_BOLD}${C_CYAN}$repo_name${C_RESET} ${C_DIM}($repo_wt_count worktrees)${C_RESET} $grade_colored"

    # Show status indicators
    status_parts=()
    if (( repo_dirty > 0 )); then
      status_parts+=("${C_YELLOW}$repo_dirty dirty${C_RESET}")
    fi
    if (( repo_stale > 0 )); then
      status_parts+=("${C_RED}$repo_stale stale${C_RESET}")
    fi
    if (( ${#status_parts[@]} > 0 )); then
      print -r -- "  ${(j: | :)status_parts}"
    fi

    # Show worktrees (limit to 5)
    shown=0
    for wt in "${wt_info[@]}"; do
      (( shown >= 5 )) && break
      wt_branch="${wt%%|*}"
      wt_rest="${wt#*|}"
      wt_grade="${wt_rest%%|*}"
      wt_score="${wt_rest#*|}"
      format_grade "$wt_grade"
      wt_grade_colored="$REPLY"
      print -r -- "  ${C_DIM}├─${C_RESET} ${C_MAGENTA}${wt_branch:0:35}${C_RESET} $wt_grade_colored"
      shown=$((shown + 1))
    done

    if (( ${#wt_info[@]} > 5 )); then
      print -r -- "  ${C_DIM}└─ ... and $((${#wt_info[@]} - 5)) more${C_RESET}"
    elif (( ${#wt_info[@]} > 0 )); then
      # Change last ├─ to └─ for visual consistency
      :
    fi
    print -r -- ""
  done

  # Print summary
  print -r -- "${C_DIM}────────────────────────────────────────────────────────────────────${C_RESET}"
  print -r -- ""
  print -r -- "${C_BOLD}Summary${C_RESET}"
  print -r -- "  Repositories:  ${C_GREEN}$total_repos${C_RESET}"
  print -r -- "  Worktrees:     ${C_GREEN}$total_worktrees${C_RESET}"
  if (( total_dirty > 0 )); then
    print -r -- "  With changes:  ${C_YELLOW}$total_dirty${C_RESET}"
  fi
  if (( total_stale > 0 )); then
    print -r -- "  Stale (>30d):  ${C_RED}$total_stale${C_RESET}"
  fi
  print -r -- ""

  dim "Commands: grove status <repo> | grove health <repo> | grove recent"
  print -r -- ""
}
