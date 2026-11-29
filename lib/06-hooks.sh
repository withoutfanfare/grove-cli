#!/usr/bin/env zsh
# 06-hooks.sh - Hook system for extensible worktree setup

# verify_hook_path_security — Check ownership and permissions of a hook file or directory
#
# Rejects paths not owned by the current user, and paths writable by group or
# other (the middle/last octal digit having a write bit). This prevents a
# co-located user or a loosely-permissioned directory from injecting code.
verify_hook_path_security() {
  # Note: avoid naming a local 'path' — it aliases zsh's $PATH array.
  local target="$1"
  local kind="$2"   # "Hook" or "Hook directory" - used for messaging
  local current_uid="${_GROVE_UID:-$(id -u)}"
  local trusted_root="${GROVE_HOOKS_DIR:A}"
  local checked="${target:A}"
  local owner perms group_digit other_digit

  while true; do
    # Check ownership
    owner="$(file_owner_uid "$checked")" || owner=""
    if [[ "$owner" != "$current_uid" ]]; then
      warn "$kind '$checked' is not owned by current user - skipping for security"
      return 1
    fi

    # Check for group- or world-writable (unreadable perms fail closed as 777).
    # Octal write bit (2) is set when the digit is one of 2,3,6,7.
    perms="$(file_perms_octal "$checked")" || perms="777"
    # Normalise to a 3-digit owner/group/other string.
    perms="${perms: -3}"
    group_digit="${perms:1:1}"
    other_digit="${perms: -1}"
    if [[ "$group_digit" =~ [2367] ]]; then
      warn "$kind '$checked' is group-writable - skipping for security"
      return 1
    fi
    if [[ "$other_digit" =~ [2367] ]]; then
      warn "$kind '$checked' is world-writable - skipping for security"
      return 1
    fi

    [[ "$checked" == "$trusted_root" ]] && return 0
    if [[ "$checked" != "$trusted_root/"* ]]; then
      warn "$kind '$target' resolves outside the trusted hook directory - skipping for security"
      return 1
    fi
    checked="${checked:h}"
  done
}

# verify_hook_security — Check hook file ownership and permissions before execution
verify_hook_security() {
  verify_hook_path_security "$1" "Hook"
}

# Execute a single hook script in a subshell with the standard environment
#
# Arguments:
#   $1 - hook script path
#   $2 - display label (e.g. "post-add" or "post-add.d/01-setup.sh")
#   $3 - repo name
#   $4 - branch name
#   $5 - branch slug
#   $6 - worktree path
#   $7 - app URL
#   $8 - database name
#   $9 - hook event name
_run_single_hook() {
  local hook_script="$1"
  local display_label="$2"
  local repo="$3"
  local branch="$4"
  local branch_slug="$5"
  local wt_path="$6"
  local app_url="$7"
  local db_name="$8"
  local hook_name="$9"

  # A dry run names the hook and stops there: a hook may act for real.
  if [[ "${DRY_RUN:-false}" == true ]]; then
    print -r -- "     ${hook_script#$GROVE_HOOKS_DIR/}"
    return 0
  fi

  # Older installed copies of the bundled Herd hooks act on a name without checking its owner.
  if command -v herd >/dev/null 2>&1 && [[ "${hook_script:t}" == 01-herd-unsecure.sh && "$hook_name" == post-rm ]]; then
    local site="${wt_path:t}" full="${app_url#*://}"
    if ! grove_herd_site owned "$site" "$wt_path" 2>/dev/null ||
       { [[ "$full" != "$site.test" ]] && { [[ "$full" != *."$site.test" ]] || ! grove_herd_site owned "${full%.test}" "$wt_path" 2>/dev/null; }; }; then
      warn "Skipped Herd cleanup: cannot verify ownership of '$site' and its URL"
      return 0
    fi
  fi

  # The subshell's exit status (and therefore this function's return value) is
  # the hook's own exit status, so callers can gate on pre-* hook failures.
  (
    ensure_tool_path
    export GROVE_REPO="$repo"
    export GROVE_BRANCH="$branch"
    export GROVE_BRANCH_SLUG="$branch_slug"
    export GROVE_PATH="$wt_path"
    export GROVE_URL="$app_url"
    export GROVE_DB_NAME="$db_name"
    export GROVE_HOOK_NAME="$hook_name"
    # Control flags for hooks
    [[ "$NO_BACKUP" == true ]] && export GROVE_NO_BACKUP="true"
    [[ "$DROP_DB" == true ]] && export GROVE_DROP_DB="true"
    # Whether -f was passed. Exported so a hook can REPORT that a removal was
    # forced — never so it can skip its own checks. Forcing git and accepting
    # the loss of unrecorded work are different decisions.
    [[ "$FORCE" == true ]] && export GROVE_FORCE="true"

    # Run hook from the worktree directory
    cd "$wt_path" 2>/dev/null || cd "$HOME"

    # Redirect stdin from /dev/null so hooks cannot deadlock by waiting on
    # input (e.g. during bulk or JSON flows).
    local hook_status=0
    "$hook_script" </dev/null >&2 || hook_status=$?

    if [[ $hook_status -eq 0 ]]; then
      ok "$display_label completed"
    else
      warn "$display_label exited with non-zero status"
    fi

    exit $hook_status
  )
}

# skip_hooks_without_database — Return 0 (skip) when the database is unknown
#
# Pulling and rebasing never touch a database, so pull/sync proceed without
# one. Their hooks might (migrations, cache rebuilds), so with no recorded
# database they are skipped, with a warning when any would have run, rather
# than run against whatever .env happens to point at.
skip_hooks_without_database() {
  local hook_name="$1" repo="$2" branch="$3" db_name="$4"
  [[ -z "$db_name" ]] || return 1
  setopt local_options bare_glob_qual
  local -a pending=("$GROVE_HOOKS_DIR/$hook_name"(N) "$GROVE_HOOKS_DIR/$hook_name.d"/*(N-.) "$GROVE_HOOKS_DIR/$hook_name.d/$repo"/*(N-.))
  (( ${#pending} == 0 )) ||
    warn "Skipped $hook_name hooks: no database is recorded for '$branch' (record it in grove-database or DB_DATABASE in .env to run them)"
  return 0
}

# run_hooks — Execute lifecycle hooks (global, numbered, and repo-specific) for an event
run_hooks() {
  local hook_name="$1"
  local repo="$2"
  local branch="$3"
  local wt_path="$4"
  local app_url="$5"
  local db_name="$6"

  # Glob qualifiers below need bare_glob_qual; no_nomatch keeps an empty .d
  # directory from raising a "no matches found" error. Script ordering is
  # handled by the numeric-aware (on) parameter sort on the merged hook list,
  # so 2 runs before 10 (not lexical 10 then 2).
  setopt local_options bare_glob_qual no_nomatch

  # Generate branch slug for hooks that need it
  slugify_branch "$branch"
  local branch_slug="$REPLY"

  # pre-* phases are gating: any failing hook makes run_hooks return non-zero so
  # the lifecycle callers abort. post-* phases stay non-fatal (warn only).
  local is_gating=0
  [[ "$hook_name" == pre-* ]] && is_gating=1
  local overall_status=0

  # Check if hooks directory exists
  [[ -d "$GROVE_HOOKS_DIR" ]] || return 0
  verify_hook_path_security "$GROVE_HOOKS_DIR" "Hook directory" || return $is_gating

  local hook_file="$GROVE_HOOKS_DIR/$hook_name"

  # Check if hook exists and is owner-executable. Ownership is enforced by
  # verify_hook_security, so '-x' here matches the owner-execute 'x' glob
  # qualifier used for the .d/ scripts below.
  if [[ -x "$hook_file" ]]; then
    # Security check before executing
    if ! verify_hook_security "$hook_file"; then
      [[ $is_gating -eq 1 ]] && overall_status=1
    else
      [[ "${DRY_RUN:-false}" == true ]] || info "Running ${C_CYAN}$hook_name${C_RESET} hook..."
      if ! _run_single_hook "$hook_file" "Hook ${C_CYAN}$hook_name${C_RESET}" \
        "$repo" "$branch" "$branch_slug" "$wt_path" "$app_url" "$db_name" "$hook_name"; then
        [[ $is_gating -eq 1 ]] && overall_status=1
      fi
    fi
  elif [[ -f "$hook_file" ]]; then
    dim "  Hook $hook_name exists but is not executable. Run: chmod +x $hook_file"
    [[ $is_gating -eq 1 ]] && overall_status=1
  fi

  # Also check for numbered hooks (post-add.d/*.sh pattern for multiple hooks).
  # Global hooks and repo-specific hooks (from the subdirectory matching the
  # repo name) are merged and run in a single sequence ordered by script
  # filename, so a repo hook numbered 02 runs between global 01 and 03.
  # Identical filenames run global first, then repo, so the repo hook can
  # override the global hook's work.
  local hooks_d="$GROVE_HOOKS_DIR/${hook_name}.d"
  if [[ -d "$hooks_d" ]]; then
    if ! verify_hook_path_security "$hooks_d" "Hook directory"; then
      [[ $is_gating -eq 1 ]] && overall_status=1
      return $overall_status
    fi

    local repo_hooks_d="$hooks_d/$repo"
    local include_repo_hooks=0
    if [[ -d "$repo_hooks_d" ]]; then
      if verify_hook_path_security "$repo_hooks_d" "Hook directory"; then
        include_repo_hooks=1
      else
        [[ $is_gating -eq 1 ]] && overall_status=1
      fi
    fi

    # Decorate each hook as "<filename>\t<0|1>\t<path>" (0=global, 1=repo)
    # so one numeric-aware sort (the (on) expansion flags) yields the merged
    # order; the path is recovered from after the last tab. Executable files
    # retain extensionless-hook support, while non-executable *.sh files remain
    # candidates so a pre-* hook fails closed instead of disappearing silently.
    local -a hook_entries
    local hook_script
    for hook_script in "$hooks_d"/*(N-.); do
      [[ -x "$hook_script" || "$hook_script" == *.sh ]] || continue
      hook_entries+=("${hook_script:t}"$'\t'0$'\t'"$hook_script")
    done
    if [[ $include_repo_hooks -eq 1 ]]; then
      for hook_script in "$repo_hooks_d"/*(N-.); do
        [[ -x "$hook_script" || "$hook_script" == *.sh ]] || continue
        hook_entries+=("${hook_script:t}"$'\t'1$'\t'"$hook_script")
      done
    fi

    local entry script_name display_path
    for entry in "${(on)hook_entries[@]}"; do
      hook_script="${entry##*$'\t'}"

      case "${hook_script:t}" in
        *.bak|*.orig|*'~'|*' copy.sh'|*' copy '<->.sh) continue ;;
      esac
      if [[ ! -x "$hook_script" ]]; then
        dim "  Hook ${hook_script:t} exists but is not executable. Run: chmod +x $hook_script"
        [[ $is_gating -eq 1 ]] && overall_status=1
        continue
      fi

      # Security check before executing
      if ! verify_hook_security "$hook_script"; then
        [[ $is_gating -eq 1 ]] && overall_status=1
        continue
      fi

      script_name="${hook_script:t}"
      display_path="$script_name"
      [[ "$hook_script" == "$repo_hooks_d/"* ]] && display_path="$repo/$script_name"

      [[ "${DRY_RUN:-false}" == true ]] || info "Running ${C_CYAN}$hook_name.d/$display_path${C_RESET}..."
      if ! _run_single_hook "$hook_script" "  $display_path" \
        "$repo" "$branch" "$branch_slug" "$wt_path" "$app_url" "$db_name" "$hook_name"; then
        [[ "$hook_name" == post-add && "$script_name" == 03-create-database.sh ]] && return 1
        [[ $is_gating -eq 1 ]] && overall_status=1
      fi
    done
  fi

  return $overall_status
}
