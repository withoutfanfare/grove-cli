#!/usr/bin/env bats
load '../test-helper'

setup() {
  bats_require_minimum_version 1.5.0
  setup_test_environment
  export HOME="$TEST_TEMP_DIR/home" HERD_CONFIG="$TEST_TEMP_DIR/herd-config"
  mkdir -p "$HOME" "$TEST_TEMP_DIR/bin" "$HERD_CONFIG/valet/"{Sites,Nginx,Certificates}
  export PATH="$TEST_TEMP_DIR/bin:$PATH"
  printf '#!/bin/sh\necho "$*" >> "$TEST_TEMP_DIR/herd-called"\n' > "$TEST_TEMP_DIR/bin/herd"
  chmod +x "$TEST_TEMP_DIR/bin/herd"
}

teardown() { teardown_test_environment; }

identity() {
  zsh -fc 'source "$GROVE_ROOT/lib/03-paths.sh"; source "$GROVE_ROOT/lib/05-database.sh"; "$@"' _ "$@"
}

@test "scratch fixtures intercept host services and skip restarting the desktop app" {
  local program
  for program in osascript mysql mysqldump; do
    [ "$(command -v "$program")" = "$GROVE_TEST_BIN/$program" ]
  done
  [ "$HERD_CONFIG" = "$TEST_TEMP_DIR/herd-config" ]
  [ "$GROVE_DB_HOST" = grove-test.invalid ]
  run env PATH="$GROVE_TEST_BIN:/usr/bin:/bin" zsh -fc '
    source "$GROVE_ROOT/lib/01-core.sh"
    herd() { echo "unexpected restart"; }
    osascript() { echo "unexpected Apple event"; }
    restart_herd_service
  '
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "H08 register indexes normal and bare repositories, is idempotent and refuses collisions" {
  git init -q -b main "$TEST_TEMP_DIR/normal"
  git -C "$TEST_TEMP_DIR/normal" commit --allow-empty -qm seed
  git init --bare -q "$TEST_TEMP_DIR/bare.git"
  mkdir "$TEST_TEMP_DIR/normal/sub"
  for repo in normal bare.git normal; do
    run "$GROVE_ROOT/grove" register "$TEST_TEMP_DIR/$repo"
    [ "$status" -eq 0 ]
  done
  [ -e "$HERD_ROOT/normal.git/HEAD" ]
  git --git-dir="$HERD_ROOT/normal.git" worktree list --porcelain | grep -F "$TEST_TEMP_DIR/normal"
  [ "$HERD_ROOT/bare.git/HEAD" -ef "$TEST_TEMP_DIR/bare.git/HEAD" ]
  git init -q "$TEST_TEMP_DIR/other/normal"
  run "$GROVE_ROOT/grove" register "$TEST_TEMP_DIR/other/normal"
  [ "$status" -ne 0 ]
  [ "$HERD_ROOT/normal.git/HEAD" -ef "$TEST_TEMP_DIR/normal/.git/HEAD" ]
  run "$GROVE_ROOT/grove" register "$TEST_TEMP_DIR/normal/sub"
  [ "$status" -ne 0 ]
}

@test "H07 JSON clone creates the requested initial worktree and reports partial failure" {
  git init -q -b develop "$TEST_TEMP_DIR/seed"
  git -C "$TEST_TEMP_DIR/seed" commit --allow-empty -qm seed
  run --separate-stderr "$GROVE_ROOT/grove" clone "$TEST_TEMP_DIR/seed" good develop --json
  [ "$status" -eq 0 ]
  git --git-dir="$HERD_ROOT/good.git" worktree list --porcelain | grep -Fx 'branch refs/heads/develop'
  python3 -c 'import json, sys; assert json.loads(sys.argv[1])["success"]' "$output"
  run --separate-stderr "$GROVE_ROOT/grove" clone "$TEST_TEMP_DIR/seed" partial missing --json
  [ "$status" -ne 0 ]
  [ -e "$HERD_ROOT/partial.git/HEAD" ]
  python3 -c 'import json, sys; r=json.loads(sys.argv[1]); assert not r["success"] and r["repo"] == "partial" and "cloned" in r["message"].lower()' "$output"
}

@test "L12 clone uses PATH git and honours the caller's SSH command" {
  git init -q -b main "$TEST_TEMP_DIR/seed"
  git -C "$TEST_TEMP_DIR/seed" commit --allow-empty -qm seed
  export REAL_FIXTURE_GIT="$(command -v git)"
  cat > "$TEST_TEMP_DIR/bin/git" <<'WRAPPER'
#!/bin/sh
printf '%s|%s\n' "$GIT_SSH_COMMAND" "$*" >> "$TEST_TEMP_DIR/git-calls"
exec "$REAL_FIXTURE_GIT" "$@"
WRAPPER
  chmod +x "$TEST_TEMP_DIR/bin/git"
  run env GIT_SSH_COMMAND=fixture-ssh "$GROVE_ROOT/grove" clone "$TEST_TEMP_DIR/seed" local-copy --json
  [ "$status" -eq 0 ]
  grep -Fq "fixture-ssh|clone --bare" "$TEST_TEMP_DIR/git-calls"
  ! grep -Fq '/usr/bin/ssh|' "$TEST_TEMP_DIR/git-calls"
}

