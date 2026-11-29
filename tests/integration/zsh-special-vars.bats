#!/usr/bin/env bats
# zsh-special-vars.bats - Guard against shadowing zsh special parameters
# (path, status, prompt, options, cdpath, fpath, ...) with local/typeset/declare
# in lib/.
#
# In zsh these names are SPECIAL parameters. `local path=...` clobbers $PATH for
# the function scope, so external commands silently fail ("command not found").
# This bit `check_disk_space` / `lookup_worktree_path` and broke `grove add` in
# fresh non-interactive shells (cron, CI). The bash test-mirrors cannot catch it
# because the names are not special in bash, so this enforces it statically
# against the real zsh sources via tests/lint-zsh-special-vars.sh.

load '../test-helper'

@test "lib/ does not shadow zsh special parameters (path/status/prompt/options/...)" {
  run bash "$GROVE_ROOT/tests/lint-zsh-special-vars.sh" "$GROVE_ROOT/lib"
  if [ "$status" -ne 0 ]; then
    printf '%s\n' "$output"
    false
  fi
}

@test "source lint catches refspec expansion, loop declarations and noclobber rewrites" {
  local root="$BATS_TEST_TMPDIR/lib"
  mkdir "$root"
  cat > "$root/example.sh" <<'ZSH'
example() {
  local tmp
  tmp="$(mktemp)"
  for repo in a b; do
    local value; value="$repo"
    print -r -- "$repo:refs/heads/base" > "$tmp"
  done
}
ZSH
  run python3 "$GROVE_ROOT/tests/lint-zsh-sources.py" "$root"
  [ "$status" -eq 1 ]
  [[ "$output" == *refspec* && "$output" == *loop* && "$output" == *noclobber* ]]
}
