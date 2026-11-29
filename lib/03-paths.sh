#!/usr/bin/env zsh
# 03-paths.sh - Path resolution, worktree detection, URL generation

# Return the live-site link selecting this worktree, if any (including relative links).
worktree_current_link_for() {
  local wt_path="$1" site_link
  for site_link in "$HERD_ROOT"/*-current(N@); do
    if [[ "${site_link:A}" == "${wt_path:A}" ]]; then
      print -r -- "$site_link"
      return 0
    fi
  done
  return 1
}

# slugify_string — Shared slug transform (sets REPLY)
#
# Lowercase, replace every run of non-[a-z0-9] with a single dash, then trim
# leading/trailing dashes. This is the single source of truth for both path
# generation (slugify_branch) and validation suggestions, so the two notions
# of a slug cannot diverge.
slugify_string() {
  local s="${1:l}"          # Lowercase
  s="${s//[^a-z0-9]/-}"     # Every non-[a-z0-9] char becomes a dash
  while [[ "$s" == *"--"* ]]; do
    s="${s//--/-}"          # Collapse runs of dashes
  done
  s="${s#-}"                # Trim leading dash
  s="${s%-}"                # Trim trailing dash
  REPLY="$s"
}

# slugify_branch — Convert branch name to filesystem-safe slug (sets REPLY)
slugify_branch() {
  slugify_string "$1"
}

# Previous releases used this label. It is still needed to recognise their folders.
#
# The label is used BOTH as the worktree folder name AND as the host label in
# the Herd URL: [<subdomain>.]<label>.test. It must therefore be short enough
# that the *entire* hostname — including any GROVE_URL_SUBDOMAIN prefix and the
# ".test" suffix — stays within Herd's length limit. Herd's exact ceiling is
# unconfirmed (reportedly ~60, and it is unclear whether ".test" counts), so we
# default conservatively and keep a safety buffer. The budget subtracts every
# part of the hostname that is NOT the label.
legacy_site_name_for() {
  local repo="$1"
  local branch="$2"

  local max_hostname="${GROVE_MAX_HOSTNAME:-60}"   # full-hostname ceiling
  local safety_buffer=4                            # headroom while the exact limit is unconfirmed
  local reserved=$(( 5 + safety_buffer ))          # ".test" (5) + buffer
  if [[ -n "${GROVE_URL_SUBDOMAIN:-}" ]]; then
    reserved=$(( reserved + ${#GROVE_URL_SUBDOMAIN} + 1 ))   # "<subdomain>."
  fi
  local computed_max=$(( max_hostname - reserved ))
  # Floor: a very long subdomain must not drive the budget to nonsense; always
  # leave room for the "wt-" fallback plus the 6-char uniqueness hash.
  (( computed_max < 10 )) && computed_max=10
  local max_length="${3:-$computed_max}"  # explicit caller arg still wins

  local site_name

  # For main branches, use the repo name
  if [[ "$branch" == "staging" || "$branch" == "main" || "$branch" == "master" ]]; then
    site_name="$repo"
  else
    # Use the FULL slugified branch so distinct branches that share a final
    # segment (e.g. alice/dashboard and bob/dashboard) get distinct site names
    # and never collide on directory, URL, or database.
    slugify_branch "$branch"
    site_name="$REPLY"
  fi

  # Guard against an empty or all-separator slug producing https://.test or the
  # worktrees root. Fall back to a deterministic hash of the original branch.
  if [[ -z "$site_name" ]]; then
    local fallback_hash; fallback_hash="$(print -r -- "$branch" | { md5sum 2>/dev/null || md5 2>/dev/null; } | cut -c1-8)"
    site_name="wt-${fallback_hash}"
  fi

  # If within limit, return as-is
  if (( ${#site_name} <= max_length )); then
    print -r -- "$site_name"
    return 0
  fi

  # Need to truncate - append hash for uniqueness
  # Hash is 6 chars, separator is 1 char = 7 chars reserved
  slugify_branch "$branch"
  local full_slug="$REPLY"
  local hash_suffix; hash_suffix="$(print -r -- "$full_slug" | { md5sum 2>/dev/null || md5 2>/dev/null; } | cut -c1-6)"
  local suffix_len=7  # "-" + 6-char hash
  local available=$(( max_length - suffix_len ))

  local truncated="${site_name:0:$available}"
  # Remove trailing dash if present
  truncated="${truncated%-}"
  print -r -- "${truncated}-${hash_suffix}"
}

# Hash the original names before slugification, including their boundary.
worktree_identity_hash() {
  local digest
  digest="$(printf '%s\0%s' "$1" "$2" | shasum -a 256)" || return 1
  [[ "${digest%% *}" =~ ^[0-9a-f]{64}$ ]] || return 1
  print -r -- "${digest:0:12}"
}

site_name_for() {
  local repo="$1" branch="$2" label="${4:-$2}" hash
  local budget=$(( ${GROVE_MAX_HOSTNAME:-60} - 9 ))
  [[ -z "${GROVE_URL_SUBDOMAIN:-}" ]] || (( budget -= ${#GROVE_URL_SUBDOMAIN} + 1 ))
  budget="${3:-$budget}"
  (( budget >= 14 )) || { print -u2 -- "Hostname budget is too small for a unique site label"; return 1; }
  (( budget > 63 )) && budget=63
  hash="$(worktree_identity_hash "$repo" "$branch")" || return 1
  slugify_string "$repo-$label"
  local prefix="${REPLY:0:$((budget - 13))}"
  print -r -- "${${prefix%-}:-w}-$hash"
}

# extract_feature_name — Return last path segment of a branch name
extract_feature_name() {
  local branch="$1"
  local result="$branch"

  # If branch contains a slash, extract the last segment
  if [[ "$branch" == */* ]]; then
    result="${branch##*/}"
  fi

  print -r -- "$result"
}

# check_branch_directory_match — Compare worktree dir name against branch slug
check_branch_directory_match() {
  local wt_path="$1"
  local actual_branch="$2"
  local repo="$3"

  local folder="${wt_path:t}" parent="${wt_path:h}" expected
  if [[ -z "$actual_branch" || "$actual_branch" == "${GROVE_DETACHED_BRANCH:-(detached)}" ]]; then
    print -r -- skip
  elif [[ "${parent:t}" == "${repo}-worktrees" ]]; then
    local hash; hash="$(worktree_identity_hash "$repo" "$actual_branch")" || return 1
    if [[ "$folder" == *-"$hash" || "$folder" == "$(legacy_site_name_for "$repo" "$actual_branch")" ]]; then
      print -r -- ok
    else
      # An explicit move preserves the per-worktree database record and its identity hash.
      local sidecar
      if [[ -d "$wt_path" ]] && sidecar="$(worktree_database_file "$wt_path")" &&
          [[ -f "$sidecar" && ! -L "$sidecar" && "$(<"$sidecar")" == *"__$hash" ]]; then
        print -r -- ok
        return 0
      fi
      # A custom folder (--dir, or a repo with no per-worktree database) is still on the
      # branch it was made for when its own HEAD log records no branch switch.
      # shortcut: an empty or expired HEAD log (90 days idle) proves nothing, so it still warns.
      local head_log
      if [[ -d "$wt_path" ]] &&
          head_log="$(git -C "$wt_path" reflog show --format=%gs HEAD 2>/dev/null)" &&
          [[ -n "$head_log" && "$head_log" != *"checkout: moving from "* ]]; then
        print -r -- ok
        return 0
      fi
      expected="$(site_name_for "$repo" "$actual_branch")" || return 1
      print -r -- "mismatch|$expected"
    fi
  elif [[ "$folder" == "${repo}--"* ]]; then
    slugify_branch "$actual_branch"
    [[ "$folder" == "${repo}--$REPLY" ]] && print -r -- ok || print -r -- "mismatch|${repo}--$REPLY"
  else
    print -r -- skip
  fi
}

# lookup_worktree_path — Find actual worktree path for a branch from git records
lookup_worktree_path() {
  local repo="$1"
  local branch="$2"
  local git_dir; git_dir="$(git_dir_for "$repo")"

  [[ -d "$git_dir" ]] || return 0

  local out; out="$(git --git-dir="$git_dir" worktree list --porcelain 2>/dev/null)" || return 0

  # NB: not 'path' — in zsh that is the special array bound to $PATH.
  local wt_path="" current_branch="" line=""
  while IFS= read -r line; do
    if [[ -z "$line" ]]; then
      if [[ "$current_branch" == "$branch" && -n "$wt_path" ]]; then
        print -r -- "$wt_path"
        return 0
      fi
      wt_path=""
      current_branch=""
      continue
    fi
    [[ "$line" == worktree\ * ]] && wt_path="${line#worktree }"
    [[ "$line" == branch\ refs/heads/* ]] && current_branch="${line#branch refs/heads/}"
  done <<< "$out"

  # Handle last entry (no trailing blank line)
  if [[ "$current_branch" == "$branch" && -n "$wt_path" ]]; then
    print -r -- "$wt_path"
    return 0
  fi

  return 0
}

# resolve_worktree_path — Resolve an existing worktree by its exact Git identity.
# Creation uses worktree_path_for instead: a computed slug cannot prove which
# branch a directory belongs to (feature/foo and feature-foo share a slug).
# Returns 1 without output when the record is missing, detached, or replaced.
resolve_worktree_path() {
  local repo="$1"
  local branch="$2"

  local actual_path; actual_path="$(lookup_worktree_path "$repo" "$branch")"
  [[ -n "$actual_path" && -d "$actual_path" ]] || return 1

  local actual_branch common_dir git_dir
  actual_branch="$(git -C "$actual_path" symbolic-ref --quiet HEAD 2>/dev/null)" || return 1
  [[ "$actual_branch" == "refs/heads/$branch" ]] || return 1
  common_dir="$(git -C "$actual_path" rev-parse --git-common-dir 2>/dev/null)" || return 1
  [[ "$common_dir" == /* ]] || common_dir="$actual_path/$common_dir"
  git_dir="$(git_dir_for "$repo")"
  [[ "${common_dir:A}" == "${git_dir:A}" ]] || return 1
  print -r -- "$actual_path"
}

# resolve_detached_worktree_path — Resolve a detached worktree by its folder.
# A detached worktree has no branch to name it by, so `rm --path` targets the
# folder instead. Only an exact, registered, detached worktree of this repo
# qualifies: a worktree on a branch must still be removed by its branch.
resolve_detached_worktree_path() {
  local repo="$1" target="${2:A}" git_dir line wt="" detached=false
  git_dir="$(git_dir_for "$repo")"
  while IFS= read -r line; do
    case "$line" in
      "worktree "*) wt="${line#worktree }"; detached=false ;;
      detached) detached=true ;;
      "")
        if [[ "$detached" == true && "${wt:A}" == "$target" && -d "$target" ]]; then
          print -r -- "$target"; return 0
        fi
        wt="" ;;
    esac
  done < <(git --git-dir="$git_dir" worktree list --porcelain 2>/dev/null; print)
  return 1
}

# worktree_lock_reason — Succeed when Git has the worktree locked; REPLY holds the reason
#
# The lock is Git's own (`git worktree lock`), so `grove lock`, Git, Codex and
# other worktree tools all see the same thing. Read from the repository, not the
# folder, so a locked worktree whose folder is offline still reads as locked.
worktree_lock_reason() {
  local git_dir="$1" target="${2:A}" line wt=""
  REPLY=""
  while IFS= read -r line; do
    case "$line" in
      "worktree "*) wt="${line#worktree }" ;;
      locked|"locked "*)
        if [[ "${wt:A}" == "$target" ]]; then
          REPLY="${${line#locked}# }"
          # Git quotes a reason holding quotes or backslashes ("{\"owner\":…}"); show it plainly.
          if [[ "$REPLY" == \"*\" ]]; then
            REPLY="${${REPLY:1:-1}//\\\"/\"}"
            REPLY="${REPLY//\\\\/\\}"
          fi
          return 0
        fi ;;
    esac
  done < <(git --git-dir="$git_dir" worktree list --porcelain 2>/dev/null)
  return 1
}

# detect_current_worktree — Auto-detect repo and branch from cwd (sets DETECTED_REPO/BRANCH)
detect_current_worktree() {
  DETECTED_REPO=""
  DETECTED_BRANCH=""

  # Check if we're in a git directory
  local git_dir; git_dir="$(git rev-parse --git-dir 2>/dev/null)" || return 1

  # Get the worktree root
  local wt_root; wt_root="$(git rev-parse --show-toplevel 2>/dev/null)" || return 1

  # Registered checkouts can live outside HERD_ROOT. Compare Git directories
  # before attempting to infer a repository name from the folder layout.
  local common registered
  common="$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || return 1
  for registered in "$HERD_ROOT"/*.git(N@); do
    if [[ "${registered:A}" == "${common:A}" ]]; then
      DETECTED_REPO="${${registered:t}%.git}"
      DETECTED_BRANCH="$(git branch --show-current 2>/dev/null)" || return 1
      [[ -n "$DETECTED_BRANCH" ]]
      return $?
    fi
  done

  # Check if the worktree is under HERD_ROOT
  [[ "${wt_root:A}" == "${HERD_ROOT:A}"/* ]] || return 1

  # Get the folder name and parent
  local folder="${wt_root:t}"
  local parent="${wt_root:h}"
  local parent_name="${parent:t}"

  # Try to find the bare repo by checking the git-dir path
  # For worktrees, git-dir is like: /path/to/repo.git/worktrees/worktree-name
  if [[ "$git_dir" == *"/worktrees/"* ]]; then
    # Extract bare repo path
    local bare_repo="${git_dir%/worktrees/*}"
    DETECTED_REPO="${${bare_repo:t}%.git}"
  # New structure: {repo}-worktrees/{folder}
  elif [[ "$parent_name" == *"-worktrees" ]]; then
    DETECTED_REPO="${parent_name%-worktrees}"
  # Legacy: folder matches repo name (main worktree)
  elif [[ -d "$HERD_ROOT/${folder}.git" ]]; then
    DETECTED_REPO="$folder"
  # Legacy: extract repo from folder name (repo--slug pattern)
  elif [[ "$folder" == *"--"* ]]; then
    DETECTED_REPO="${folder%%--*}"
  else
    return 1
  fi

  # Verify the bare repo exists
  [[ -d "$HERD_ROOT/${DETECTED_REPO}.git" ]] || return 1

  # Get the current branch
  DETECTED_BRANCH="$(git branch --show-current 2>/dev/null)" || return 1
  [[ -n "$DETECTED_BRANCH" || "${1:-}" == --allow-detached ]] || return 1

  return 0
}

# require_repo — Return repo name from argument or auto-detection
require_repo() {
  local repo="$1"
  if [[ -z "$repo" ]]; then
    if detect_current_worktree; then
      print -r -- "$DETECTED_REPO"
      return 0
    fi
    return 1
  fi
  print -r -- "$repo"
}

# require_repo_branch — Return "repo branch" from arguments or auto-detection
require_repo_branch() {
  local repo="$1"
  local branch="$2"

  if [[ -z "$repo" ]]; then
    if detect_current_worktree; then
      print -r -- "$DETECTED_REPO $DETECTED_BRANCH"
      return 0
    fi
    return 1
  fi

  if [[ -z "$branch" ]]; then
    # Repo provided but no branch - use fzf or fail
    return 1
  fi

  print -r -- "$repo $branch"
}

# git_dir_for — Return absolute path to the bare repo directory for a repository
git_dir_for() {
  local repo="$1"
  print -r -- "$HERD_ROOT/${repo}.git"
}

# worktree_path_for — Compute expected worktree directory path for a repo/branch pair
worktree_path_for() {
  local repo="$1"
  local branch="$2"
  local site_name; site_name="$(site_name_for "$repo" "$branch" "" "${3:-}")" || return 1
  print -r -- "$HERD_ROOT/${repo}-worktrees/${site_name}"
}

# url_for — Generate the local development URL for a worktree
url_for() {
  local repo="$1"
  local branch="$2"
  local site_name; site_name="$(site_name_for "$repo" "$branch" "" "${3:-}")" || return 1

  # Build URL: [subdomain.]site-name.test
  # Site name is the folder name under {repo}-worktrees/
  if [[ -n "$GROVE_URL_SUBDOMAIN" ]]; then
    print -r -- "https://${GROVE_URL_SUBDOMAIN}.${site_name}.test"
  else
    print -r -- "https://${site_name}.test"
  fi
}

# Existing worktrees may have an alias or have moved since creation.
worktree_site_url() {
  local wt_path="$1"
  print -r -- "https://${GROVE_URL_SUBDOMAIN:+${GROVE_URL_SUBDOMAIN}.}${wt_path:t}.test"
}

# resolve_recent_shortcut — Resolve @N shortcut to branch name by modification time
resolve_recent_shortcut() {
  local repo="$1"
  local shortcut="$2"
  local git_dir; git_dir="$(git_dir_for "$repo")"

  [[ -d "$git_dir" ]] || return 1

  # Extract index from shortcut (e.g., @1 -> 1)
  local idx="${shortcut#@}"
  [[ "$idx" =~ ^[0-9]+$ ]] || return 1
  (( idx > 0 )) || return 1

  # Collect worktrees with their modification times
  local entries=()
  local out="$(git --git-dir="$git_dir" worktree list --porcelain 2>/dev/null)" || return 1

  # Declare loop variables outside to avoid zsh re-declaration output
  local wt_path="" branch="" line="" mtime=""
  while IFS= read -r line; do
    if [[ -z "$line" ]]; then
      if [[ -n "$wt_path" && -n "$branch" && "$wt_path" != *.git && -d "$wt_path" ]]; then
        mtime="$(worktree_activity_time "$wt_path" || echo 0)"
        entries+=("$mtime|$branch")
      fi
      wt_path=""
      branch=""
      continue
    fi
    [[ "$line" == worktree\ * ]] && wt_path="${line#worktree }"
    [[ "$line" == branch\ refs/heads/* ]] && branch="${line#branch refs/heads/}"
  done <<< "$out"

  # Handle last entry
  if [[ -n "$wt_path" && -n "$branch" && "$wt_path" != *.git && -d "$wt_path" ]]; then
    mtime="$(worktree_activity_time "$wt_path" || echo 0)"
    entries+=("$mtime|$branch")
  fi

  # Sort by mtime descending and get the Nth entry
  if (( ${#entries[@]} == 0 )); then
    return 1
  fi

  local sorted; sorted="$(printf '%s\n' "${entries[@]}" | sort -t'|' -k1 -nr)"
  local result; result="$(print -r -- "$sorted" | sed -n "${idx}p")"

  if [[ -z "$result" ]]; then
    return 1
  fi

  # Extract branch from result
  print -r -- "${result#*|}"
  return 0
}

# fuzzy_match_branch — Find best matching worktree branch for a query string
fuzzy_match_branch() {
  local repo="$1"
  local query="$2"
  local git_dir; git_dir="$(git_dir_for "$repo")"

  [[ -d "$git_dir" ]] || return 1

  # Get all branches with worktrees
  local branches=()
  local out; out="$(git --git-dir="$git_dir" worktree list --porcelain 2>/dev/null)" || return 1

  local line="" branch=""
  while IFS= read -r line; do
    if [[ "$line" == branch\ refs/heads/* ]]; then
      branch="${line#branch refs/heads/}"
      branches+=("$branch")
    fi
  done <<< "$out"

  (( ${#branches[@]} == 0 )) && return 1

  # 1. Try exact match
  for b in "${branches[@]}"; do
    [[ "$b" == "$query" ]] && { print -r -- "$b"; return 0; }
  done

  # 2. Try slug match (query might be slugified)
  # Declare loop variables outside to avoid zsh re-declaration output
  slugify_branch "$query"
  local query_slug="$REPLY"
  local b_slug b_lower score
  for b in "${branches[@]}"; do
    slugify_branch "$b"
    b_slug="$REPLY"
    [[ "$b_slug" == "$query_slug" ]] && { print -r -- "$b"; return 0; }
  done

  # 3. Try substring match (case-insensitive)
  local query_lower="${query:l}"
  for b in "${branches[@]}"; do
    b_lower="${b:l}"
    [[ "$b_lower" == *"$query_lower"* ]] && { print -r -- "$b"; return 0; }
  done

  # 4. Try word boundary match (e.g., "feat-auth" matches "feature/auth-improvements")
  local best_match="" best_score=0
  for b in "${branches[@]}"; do
    _fuzzy_score "$query" "$b"
    score="$REPLY"
    if (( score > best_score )); then
      best_score=$score
      best_match="$b"
    fi
  done

  if [[ -n "$best_match" && best_score -gt 0 ]]; then
    print -r -- "$best_match"
    return 0
  fi

  return 1
}

# Calculate fuzzy match score between a query and candidate string
#
# Scores character matches with bonuses for word boundary positions
# (after '/' or '-'). Returns 0 if not all query characters matched.
#
# Arguments:
#   $1 - query string
#   $2 - candidate string
#
# Output:
#   Integer score (higher is better, 0 means no match)
_fuzzy_score() {
  local query="$1"
  local candidate="$2"
  local score=0

  # Lowercase for comparison
  local q="${query:l}"
  local c="${candidate:l}"

  # Score for consecutive character matches at word boundaries
  local q_idx=0
  local q_len=${#q}

  for (( i=0; i<${#c}; i++ )); do
    if (( q_idx >= q_len )); then
      break
    fi
    if [[ "${c:$i:1}" == "${q:$q_idx:1}" ]]; then
      # Check if at word boundary (start, after /, after -)
      if (( i == 0 )) || [[ "${c:$((i-1)):1}" == "/" ]] || [[ "${c:$((i-1)):1}" == "-" ]]; then
        score=$((score + 10))  # Word boundary match
      else
        score=$((score + 1))   # Mid-word match
      fi
      q_idx=$((q_idx + 1))
    fi
  done

  # Only count if all query chars were matched
  if (( q_idx < q_len )); then
    score=0
  fi

  REPLY="$score"
}

# resolve_branch_ref — Resolve branch ref from @N shortcut, fuzzy query, or exact name
resolve_branch_ref() {
  local repo="$1"
  local ref="$2"

  # Check for @N shortcut
  if [[ "$ref" == @[0-9]* ]]; then
    local resolved; resolved="$(resolve_recent_shortcut "$repo" "$ref")"
    if [[ -n "$resolved" ]]; then
      print -r -- "$resolved"
      return 0
    fi
    return 1
  fi

  # Try direct lookup first
  local wt_path; wt_path="$(lookup_worktree_path "$repo" "$ref")"
  if [[ -n "$wt_path" ]]; then
    print -r -- "$ref"
    return 0
  fi

  # Try fuzzy match
  local matched; matched="$(fuzzy_match_branch "$repo" "$ref")"
  if [[ -n "$matched" ]]; then
    print -r -- "$matched"
    return 0
  fi

  # Return original (might be a new branch)
  print -r -- "$ref"
  return 0
}
