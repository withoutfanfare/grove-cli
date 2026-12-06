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

@test "H02 site names distinguish repositories, normalised branches and main branches" {
  local name
  name="$(identity site_name_for repo-a feature/x)"
  [ "$name" != "$(identity site_name_for repo-b feature/x)" ]
  [ "$name" != "$(identity site_name_for repo-a feature-x)" ]
  [ "$name" != "$(identity site_name_for repo_a feature/x)" ]
  [ "$(identity site_name_for repo main)" != "$(identity site_name_for repo staging)" ]
  [ "$name" = "$(identity site_name_for repo-a feature/x)" ]
}

@test "H02 cleanup keeps a different site's links, nginx configuration and certificate" {
  local valet="$HERD_CONFIG/valet"
  mkdir -p "$TEST_TEMP_DIR/other/develop"
  ln -s "$TEST_TEMP_DIR/other/develop" "$valet/Sites/develop"
  touch "$valet/Nginx/develop.test" "$valet/Certificates/develop.test.crt"
  run env GROVE_PATH="$TEST_TEMP_DIR/missing/develop" GROVE_URL=https://develop.test bash "$GROVE_ROOT/examples/hooks/post-rm.d/01-herd-unsecure.sh"
  [ -L "$valet/Sites/develop" ]
  [ -e "$valet/Nginx/develop.test" ]
  [ -e "$valet/Certificates/develop.test.crt" ]
  [ ! -e "$TEST_TEMP_DIR/herd-called" ]
}

@test "M01 database names distinguish repositories and branches with equal slugs" {
  local db
  db="$(identity db_name_for my-app feature/x)"
  [ "$db" != "$(identity db_name_for my_app feature/x)" ]
  [ "$db" != "$(identity db_name_for my-app feature-x)" ]
  [[ "$db" =~ ^[a-z0-9_]+$ ]]
  [ "${#db}" -le 64 ]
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
  run --separate-stderr "$GROVE_ROOT/grove" repos --json
  [ "$status" -eq 0 ]
  python3 -c 'import json,sys; assert {r["name"]:r["worktrees"] for r in json.loads(sys.argv[1])} == {"normal":1,"bare":0}' "$output"
  run --separate-stderr "$GROVE_ROOT/grove" ls normal --json
  [ "$status" -eq 0 ]
  python3 -c 'import json,os,sys; r,=json.loads(sys.argv[1]); assert r["branch"]=="main" and os.path.samefile(r["path"],sys.argv[2])' "$output" "$TEST_TEMP_DIR/normal"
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

@test "M30 current and legacy names match their branch, a switched branch is reported" {
  local wt="$HERD_ROOT/app-worktrees"
  [ "$(identity check_branch_directory_match "$wt/feature-login" feature/login app)" = ok ]
  [ "$(identity check_branch_directory_match "$wt/$(identity site_name_for app feature/login)" feature/login app)" = ok ]
  [[ "$(identity check_branch_directory_match "$wt/feature-login" other app)" == mismatch\|* ]]
}

@test "M31 a custom folder name (--dir) matches until its branch is switched" {
  git init -q -b main "$TEST_TEMP_DIR/seed"
  git -C "$TEST_TEMP_DIR/seed" commit --allow-empty -qm seed
  git clone -q --bare "$TEST_TEMP_DIR/seed" "$HERD_ROOT/app.git"
  git --git-dir="$HERD_ROOT/app.git" config core.logAllRefUpdates true
  local short="$HERD_ROOT/app-worktrees/s1"
  git --git-dir="$HERD_ROOT/app.git" worktree add -q -b feature/login "$short" main
  git -C "$short" commit --allow-empty -qm work
  [ "$(identity check_branch_directory_match "$short" feature/login app)" = ok ]
  git -C "$short" switch -q -c other
  [[ "$(identity check_branch_directory_match "$short" other app)" == mismatch\|* ]]
}

@test "M01 ownership check sees databases selected by a different registered repo" {
  for repo in first second; do
    git init -q -b main "$TEST_TEMP_DIR/$repo"
    git -C "$TEST_TEMP_DIR/$repo" commit --allow-empty -qm seed
    git clone -q --bare "$TEST_TEMP_DIR/$repo" "$HERD_ROOT/$repo.git"
    git --git-dir="$HERD_ROOT/$repo.git" worktree add -q "$HERD_ROOT/$repo-worktrees/main" main
  done
  local first="$HERD_ROOT/first-worktrees/main" other="$HERD_ROOT/second-worktrees/main"
  printf 'shared\n' > "$(git -C "$first" rev-parse --git-path grove-database)"
  printf 'DB_DATABASE=shared\n' > "$other/.env"
  run zsh -fc '
    for module in 00-header 01-core 03-paths 04-git 05-database; do source "$GROVE_ROOT/lib/$module.sh"; done
    worktree_database_is_private first "$1" shared && exit 0
    print -r -- "$REPLY"; exit 1
  ' _ "$first"
  [ "$status" -ne 0 ]
  [[ "$output" == *"also selected"*second-worktrees* ]]
}

@test "M01 add refuses a database already present before worktree setup runs" {
  git init -q -b main "$TEST_TEMP_DIR/seed"
  git -C "$TEST_TEMP_DIR/seed" commit --allow-empty -qm seed
  git clone -q --bare "$TEST_TEMP_DIR/seed" "$HERD_ROOT/demo.git"
  mkdir -p "$GROVE_HOOKS_DIR/post-add.d"
  printf '#!/bin/sh\ntouch "$TEST_TEMP_DIR/creator-ran"\n' > "$GROVE_HOOKS_DIR/post-add.d/03-create-database.sh"
  printf '#!/bin/sh\nprintf "1\\n"\n' > "$TEST_TEMP_DIR/bin/mysql"
  chmod +x "$GROVE_HOOKS_DIR/post-add.d/03-create-database.sh" "$TEST_TEMP_DIR/bin/mysql"
  run --separate-stderr "$GROVE_ROOT/grove" add demo main --json
  [ "$status" -ne 0 ]
  [[ "$output" == *DATABASE_IN_USE* ]]
  [ ! -e "$TEST_TEMP_DIR/creator-ran" ]
  [ ! -d "$HERD_ROOT/demo-worktrees" ]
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

@test "H02 owned dangling relative links are cleaned, unclaimed Herd files are preserved" {
  local valet="$HERD_CONFIG/valet" wt="$TEST_TEMP_DIR/gone/develop"
  mkdir -p "${wt%/*}"
  ln -s ../../../gone/develop "$valet/Sites/develop"
  touch "$valet/Nginx/develop.test" "$valet/Certificates/develop.test.crt"
  run env GROVE_PATH="$wt" GROVE_URL=https://develop.test bash "$GROVE_ROOT/examples/hooks/post-rm.d/01-herd-unsecure.sh"
  [ "$status" -eq 0 ]
  [ ! -L "$valet/Sites/develop" ]
  [ ! -e "$valet/Nginx/develop.test" ]
  [ ! -e "$valet/Certificates/develop.test.crt" ]
  grep -Fxq 'unsecure develop' "$TEST_TEMP_DIR/herd-called"
  touch "$valet/Nginx/develop.test"
  run env GROVE_PATH="$wt" GROVE_URL=https://develop.test bash "$GROVE_ROOT/examples/hooks/post-rm.d/01-herd-unsecure.sh"
  [ "$status" -ne 0 ]
  [ -e "$valet/Nginx/develop.test" ]
}

@test "H02 creation refuses a stale site link even if its path might be reused" {
  local wt="$TEST_TEMP_DIR/gone/develop"
  ln -s "$wt" "$HERD_CONFIG/valet/Sites/develop"
  run bash -c 'source "$GROVE_ROOT/examples/hooks/_lib/herd-site.sh"; grove_herd_site available develop "$1"' _ "$wt"
  [ "$status" -ne 0 ]
}
