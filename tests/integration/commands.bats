#!/usr/bin/env bats
# commands.bats - Integration tests for grove commands
#
# These tests verify command-line parsing, help output, and validation
# without requiring a full git repository setup

load '../test-helper'

setup() {
  bats_require_minimum_version 1.5.0
  setup_test_environment

  # Export grove script path for testing
  export GROVE_SCRIPT="$GROVE_ROOT/grove"

  # Create templates directory with test templates
  mkdir -p "$TEST_TEMP_DIR/.grove/templates"

  cat > "$TEST_TEMP_DIR/.grove/templates/laravel.conf" << 'EOF'
TEMPLATE_DESC="Laravel full setup"
GROVE_SKIP_DB=false
GROVE_SKIP_COMPOSER=false
EOF

  cat > "$TEST_TEMP_DIR/.grove/templates/node.conf" << 'EOF'
TEMPLATE_DESC="Node.js only"
GROVE_SKIP_COMPOSER=true
GROVE_SKIP_DB=true
EOF

  cat > "$TEST_TEMP_DIR/.grove/templates/minimal.conf" << 'EOF'
TEMPLATE_DESC="Minimal setup"
GROVE_SKIP_DB=true
GROVE_SKIP_NPM=true
GROVE_SKIP_COMPOSER=true
GROVE_SKIP_BUILD=true
GROVE_SKIP_MIGRATE=true
GROVE_SKIP_HERD=true
EOF
}

teardown() {
  teardown_test_environment
}

# Helper to run grove with test environment
run_grove() {
  HERD_ROOT="$HERD_ROOT" \
  GROVE_HOOKS_DIR="$GROVE_HOOKS_DIR" \
  GROVE_TEMPLATES_DIR="$TEST_TEMP_DIR/.grove/templates" \
  NO_COLOR=1 \
  run zsh "$GROVE_SCRIPT" "$@"
}

# ============================================================================
# Help and version
# ============================================================================

@test "grove --help: shows usage information" {
  run_grove --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"USAGE"* ]]
  [[ "$output" == *"CORE COMMANDS"* ]]
}

@test "grove --version: shows version number" {
  run_grove --version
  [ "$status" -eq 0 ]
  [[ "$output" == *"grove version"* ]]
  [[ "$output" == *"4."* ]]
}

@test "grove help: shows usage (alternative syntax)" {
  run_grove help
  [ "$status" -eq 0 ]
  [[ "$output" == *"USAGE"* ]]
}

@test "bare help is passed through when it is a command argument" {
  run_grove exec-all definitelymissing echo help
  [ "$status" -ne 0 ]
  [[ "$output" != *"CORE COMMANDS"* ]]
}

@test "exec never silently strips a grove flag from the user command" {
  local src="$TEST_TEMP_DIR/exec-src"
  git init -q -b main "$src"
  git -C "$src" -c user.email=t@t.t -c user.name=T commit -q --allow-empty -m init
  git clone -q --bare "$src" "$HERD_ROOT/app.git"
  git --git-dir="$HERD_ROOT/app.git" worktree add -q "$HERD_ROOT/app--main" main

  # -f is also a grove flag: refuse loudly rather than run a different command.
  run_grove exec app main printf '%s|' -f
  [ "$status" -ne 0 ]
  [[ "$output" == *"ambiguous"*"--"* ]]
  run_grove exec app main php -v
  [ "$status" -ne 0 ]
  [[ "$output" != *"grove version"* ]]

  run_grove exec app main printf '%s|' --json number --pretty
  [ "$status" -eq 0 ]
  [ "$output" = "--json|number|--pretty|" ]

  # Flags grove does not know pass through; `--` passes grove's own verbatim.
  run_grove exec app main printf '%s|' -la --force-recreate
  [ "$status" -eq 0 ]
  [ "$output" = "-la|--force-recreate|" ]
  run_grove exec -q app main -- printf '%s|' -i hello -f
  [ "$status" -eq 0 ]
  [ "$output" = "-i|hello|-f|" ]
}

@test "repos --json: no repositories is an empty array, not empty output" {
  run --separate-stderr zsh -c "HERD_ROOT='$HERD_ROOT' NO_COLOR=1 zsh '$GROVE_SCRIPT' repos --json"
  [ "$status" -eq 0 ]
  [ "$output" = "[]" ]
}

@test "--json errors stay valid JSON when the message holds control characters" {
  run --separate-stderr zsh -c "HERD_ROOT='$HERD_ROOT' NO_COLOR=1 zsh '$GROVE_SCRIPT' --json ls \$'ap\\x1bp'"
  [ "$status" -ne 0 ]
  echo "$output" | python3 -c "import json,sys; assert json.load(sys.stdin)['success'] is False"
}

@test "ls --json: an invalid per-repo DEFAULT_BASE falls back instead of corrupting the JSON" {
  local src="$TEST_TEMP_DIR/base-src"
  git init -q -b main "$src"
  git -C "$src" -c user.email=t@t.t -c user.name=T commit -q --allow-empty -m init
  git clone -q --bare "$src" "$HERD_ROOT/app.git"
  git --git-dir="$HERD_ROOT/app.git" worktree add -q "$HERD_ROOT/app--main" main
  printf 'DEFAULT_BASE=origin/x:y\n' > "$HERD_ROOT/app.git/.groveconfig"

  run --separate-stderr zsh -c "HERD_ROOT='$HERD_ROOT' NO_COLOR=1 GROVE_BASE_DEFAULT=main zsh '$GROVE_SCRIPT' ls app --json"
  [ "$status" -eq 0 ]
  echo "$output" | python3 -c "
import json, sys
row = json.load(sys.stdin)[0]
assert isinstance(row['health_score'], int), row
assert row['health_grade'] in 'ABCDF', row
assert row['base_ref'] == 'main' and row['merged'] is True, row
"
  [[ "$stderr" == *"Invalid DEFAULT_BASE"* ]]
}

@test "grove --help: lists available templates" {
  run_grove --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"AVAILABLE TEMPLATES"* ]]
  [[ "$output" == *"laravel"* ]]
  [[ "$output" == *"node"* ]]
  [[ "$output" == *"minimal"* ]]
}

@test "grove --help: shows new flags" {
  run_grove --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"--dry-run"* ]]
  [[ "$output" == *"--pretty"* ]]
  [[ "$output" == *"--template"* ]]
  [[ "$output" == *"--dir"* ]]
}

@test "grove --help: lists summary command" {
  run_grove --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"summary"* ]]
}

# ============================================================================
# grove templates - Template management
# ============================================================================

@test "grove templates: lists available templates" {
  run_grove templates
  [ "$status" -eq 0 ]
  [[ "$output" == *"laravel"* ]]
  [[ "$output" == *"node"* ]]
  [[ "$output" == *"minimal"* ]]
}

@test "grove templates: shows template descriptions" {
  run_grove templates
  [ "$status" -eq 0 ]
  [[ "$output" == *"Laravel full setup"* ]]
  [[ "$output" == *"Node.js only"* ]]
}

@test "grove templates <name>: shows detailed template info" {
  run_grove templates laravel
  [ "$status" -eq 0 ]
  [[ "$output" == *"laravel"* ]]
  [[ "$output" == *"Laravel full setup"* ]]
}

@test "grove templates: handles nonexistent template" {
  run_grove templates nonexistent
  [ "$status" -ne 0 ]
  [[ "$output" == *"not found"* ]] || [[ "$output" == *"Template"* ]]
}

# ============================================================================
# Flag parsing
# ============================================================================

@test "flag parsing: unknown flag rejected" {
  run_grove --unknown-flag
  [ "$status" -ne 0 ]
  [[ "$output" == *"Unknown flag"* ]]
}

@test "flag parsing: -t requires argument" {
  run_grove add testrepo feature/test -t
  [ "$status" -ne 0 ]
  [[ "$output" == *"Template name required"* ]] || [[ "$output" == *"-t"* ]]
}

@test "flag parsing: --template= requires value" {
  run_grove add testrepo feature/test --template=
  [ "$status" -ne 0 ]
  [[ "$output" == *"empty"* ]]
}

@test "flag parsing: services add options pass through to subcommand" {
  GROVE_SERVICES_DIR="$TEST_TEMP_DIR/.grove/services" \
    run_grove services add testapp --system-name=testsys --services=horizon:reverb --domain=testapp.test
  [ "$status" -eq 0 ]
  [[ "$output" == *"Registered app: testapp"* ]]
  grep -q "^testapp|testsys|horizon:reverb|testsys:\*|testapp.test$" "$TEST_TEMP_DIR/.grove/services/apps.conf"
}

@test "interactive add: cancelling fzf exits with a clear message under set -e" {
  run zsh -c '
    set -e
    C_BOLD="" C_RESET="" HERD_ROOT="/tmp"
    fzf(){ return 130; }
    list_repos(){ print -r -- app; }
    die(){ print -r -- "$*"; exit 1; }
    source "$1/lib/10-interactive.sh"
    interactive_add
  ' _ "$GROVE_ROOT"

  [ "$status" -eq 1 ]
  [[ "$output" == *"No repository selected"* ]]
}

@test "interactive add: reports operational fzf failures" {
  run zsh -c '
    C_BOLD="" C_RESET="" C_RED="" HERD_ROOT="/tmp"
    fzf(){ return 2; }
    list_repos(){ print -r -- app; }
    die(){ print -r -- "$*" >&2; exit 1; }
    source "$1/lib/10-interactive.sh"
    interactive_add
  ' _ "$GROVE_ROOT"

  [ "$status" -eq 1 ]
  [[ "$output" == *"fzf failed with exit status 2"* ]]
  [[ "$output" != *"No repository selected"* ]]
}

# ============================================================================
# --dir / --as flag (custom worktree folder name)
# ============================================================================

@test "add --dir: rejects empty value (--dir=)" {
  run_grove add testrepo somebranch --dir=
  [ "$status" -ne 0 ]
  [[ "$output" == *"cannot be empty"* ]]
}

@test "add --as: rejects empty value (--as=)" {
  run_grove add testrepo somebranch --as=
  [ "$status" -ne 0 ]
  [[ "$output" == *"cannot be empty"* ]]
}

@test "add --dir: requires a value when given as a bare flag at end" {
  run_grove add testrepo somebranch --dir
  [ "$status" -ne 0 ]
  [[ "$output" == *"required after --dir/--as"* ]]
}

@test "add --dir: uses alias for path URL and database while keeping branch" {
  local seed="$TEST_TEMP_DIR/seed"
  local branch="danielharding/scooda-pci-mfa-password-hardening"
  mkdir -p "$TEST_TEMP_DIR/home"
  git init -q -b main "$seed"
  git -C "$seed" config user.email test@example.invalid
  git -C "$seed" config user.name Grove-Test
  git -C "$seed" commit -q --allow-empty -m init
  git -C "$seed" branch "$branch"
  git clone -q --bare "$seed" "$HERD_ROOT/testrepo.git"

  mkdir -p "$GROVE_HOOKS_DIR/post-add.d" "$GROVE_HOOKS_DIR/post-rm.d"
  printf '#!/bin/sh\necho post-add-hook-output\n' > "$GROVE_HOOKS_DIR/post-add.d/01-chatty.sh"
  printf '#!/bin/sh\necho post-rm-hook-output\n' > "$GROVE_HOOKS_DIR/post-rm.d/01-chatty.sh"
  chmod +x "$GROVE_HOOKS_DIR/post-add.d/01-chatty.sh" "$GROVE_HOOKS_DIR/post-rm.d/01-chatty.sh"

  run --separate-stderr env \
    HOME="$TEST_TEMP_DIR/home" \
    PATH="$GROVE_TEST_BIN:/usr/bin:/bin" \
    HERD_ROOT="$HERD_ROOT" \
    GROVE_HOOKS_DIR="$GROVE_HOOKS_DIR" \
    GROVE_TEMPLATES_DIR="$TEST_TEMP_DIR/.grove/templates" \
    NO_COLOR=1 \
    zsh "$GROVE_SCRIPT" add testrepo "$branch" --dir pci-auth --json

  [ "$status" -eq 0 ]
  OUTPUT="$output" python3 -c 'import json, os; json.loads(os.environ["OUTPUT"])'
  [[ "$stderr" == *"post-add-hook-output"* ]]
  local wt db
  wt="$(worktree_path_for testrepo "$branch" pci-auth)"
  db="$(db_name_for testrepo "$branch" "" pci-auth)"
  OUTPUT="$output" python3 -c 'import json, os, sys; r=json.loads(os.environ["OUTPUT"]); wt, db, branch=sys.argv[1:]; assert r == {"path":wt,"url":"https://"+os.path.basename(wt)+".test","branch":branch,"database":db}' "$wt" "$db" "$branch"
  [ "$(git -C "$wt" branch --show-current)" = "$branch" ]

  run --separate-stderr env \
    HOME="$TEST_TEMP_DIR/home" \
    PATH="$GROVE_TEST_BIN:/usr/bin:/bin" \
    HERD_ROOT="$HERD_ROOT" \
    GROVE_HOOKS_DIR="$GROVE_HOOKS_DIR" \
    GROVE_TEMPLATES_DIR="$TEST_TEMP_DIR/.grove/templates" \
    NO_COLOR=1 \
    zsh "$GROVE_SCRIPT" rm testrepo "$branch" --force --delete-branch --json

  [ "$status" -eq 0 ]
  OUTPUT="$output" python3 -c 'import json, os; json.loads(os.environ["OUTPUT"])'
  [[ "$stderr" == *"post-rm-hook-output"* ]]
}

@test "rm --dry-run: previews the removal and changes nothing" {
  local seed="$TEST_TEMP_DIR/seed"
  local branch="feature/preview"
  local wt_path="$HERD_ROOT/testrepo-worktrees/feature-preview"
  local marker="$TEST_TEMP_DIR/hooks-ran"
  mkdir -p "$TEST_TEMP_DIR/home"
  git init -q -b main "$seed"
  git -C "$seed" config user.email test@example.invalid
  git -C "$seed" config user.name Grove-Test
  git -C "$seed" commit -q --allow-empty -m init
  git clone -q --bare "$seed" "$HERD_ROOT/testrepo.git"
  git --git-dir="$HERD_ROOT/testrepo.git" worktree add -q -b "$branch" "$wt_path" HEAD

  # Each hook leaves a mark, so a hook that runs cannot go unnoticed.
  printf 'testrepo__feature_preview\n' > "$(git -C "$wt_path" rev-parse --git-path grove-database)"
  mkdir -p "$GROVE_HOOKS_DIR/pre-rm.d" "$GROVE_HOOKS_DIR/post-rm.d"
  printf '#!/bin/sh\necho pre-rm >> "%s"\n' "$marker" > "$GROVE_HOOKS_DIR/pre-rm.d/01-mark.sh"
  printf '#!/bin/sh\necho post-rm >> "%s"\n' "$marker" > "$GROVE_HOOKS_DIR/post-rm.d/02-drop-database.sh"
  chmod +x "$GROVE_HOOKS_DIR/pre-rm.d/01-mark.sh" "$GROVE_HOOKS_DIR/post-rm.d/02-drop-database.sh"

  run --separate-stderr env \
    HOME="$TEST_TEMP_DIR/home" \
    PATH="$GROVE_TEST_BIN:/usr/bin:/bin" \
    HERD_ROOT="$HERD_ROOT" \
    GROVE_HOOKS_DIR="$GROVE_HOOKS_DIR" \
    NO_COLOR=1 \
    zsh "$GROVE_SCRIPT" rm testrepo "$branch" --dry-run --delete-branch --drop-db

  [ "$status" -eq 0 ]
  [[ "$output" == *"Dry Run Preview"* ]]
  [[ "$output" == *"$wt_path"* ]]
  [[ "$output" == *"02-drop-database.sh"* ]]
  [[ "$output" != *"Worktree removed"* ]]
  [ ! -e "$marker" ]
  [ -d "$wt_path" ]
  git --git-dir="$HERD_ROOT/testrepo.git" worktree list | grep -qF "$wt_path"
  git --git-dir="$HERD_ROOT/testrepo.git" show-ref --verify --quiet "refs/heads/$branch"

  # The real removal still works, and runs the hooks the preview listed.
  run --separate-stderr env \
    HOME="$TEST_TEMP_DIR/home" \
    PATH="$GROVE_TEST_BIN:/usr/bin:/bin" \
    HERD_ROOT="$HERD_ROOT" \
    GROVE_HOOKS_DIR="$GROVE_HOOKS_DIR" \
    NO_COLOR=1 \
    zsh "$GROVE_SCRIPT" rm testrepo "$branch" --delete-branch

  [ "$status" -eq 0 ]
  [ ! -d "$wt_path" ]
  ! git --git-dir="$HERD_ROOT/testrepo.git" show-ref --verify --quiet "refs/heads/$branch"
  [ "$(cat "$marker")" = "$(printf 'pre-rm\npost-rm')" ]
}

@test "--dry-run: refused by commands that cannot preview" {
  run_grove pull testrepo main --dry-run
  [ "$status" -ne 0 ]
  [[ "$output" == *"--dry-run"* ]]
  [[ "$output" == *"pull"* ]]
}

# ============================================================================
# Validation - error cases
# ============================================================================

@test "validation: rejects path traversal in repo name" {
  run_grove ls "../etc"
  [ "$status" -ne 0 ]
  [[ "$output" == *"path traversal"* ]] || [[ "$output" == *"Invalid"* ]]
}

@test "validation: rejects absolute path in repo name" {
  run_grove ls "/etc/passwd"
  [ "$status" -ne 0 ]
  [[ "$output" == *"absolute"* ]] || [[ "$output" == *"Invalid"* ]]
}

@test "validation: rejects path with double dots" {
  run_grove add testrepo "feature/../../../etc" --dry-run
  [ "$status" -ne 0 ]
  [[ "$output" == *"path traversal"* ]] || [[ "$output" == *"Invalid"* ]]
}

# ============================================================================
# Template validation (unit tests via test-helper validate_template_name)
# ============================================================================

@test "template validation: rejects path traversal" {
  run validate_template_name "../etc/passwd"
  [ "$status" -ne 0 ]
  [[ "$output" == *"path"* ]] || [[ "$output" == *"Invalid"* ]] || [[ "$output" == *"not allowed"* ]]
}

@test "template validation: rejects slashes in template name" {
  run validate_template_name "path/to/template"
  [ "$status" -ne 0 ]
  [[ "$output" == *"path"* ]] || [[ "$output" == *"Invalid"* ]] || [[ "$output" == *"not allowed"* ]]
}

@test "template validation: rejects special characters" {
  run validate_template_name 'test$(whoami)'
  [ "$status" -ne 0 ]
  [[ "$output" == *"Invalid"* ]] || [[ "$output" == *"only"* ]]
}

# ============================================================================
# grove doctor - System check
# ============================================================================

@test "grove doctor: runs and produces output" {
  run_grove doctor
  # doctor may return warnings (non-zero) but should produce output
  [[ "$output" == *"Checking"* ]] || [[ "$output" == *"System"* ]] || [[ "$output" == *"git"* ]]
}

@test "grove summary: errors with usage when missing args" {
  run_grove summary
  [ "$status" -ne 0 ]
  [[ "$output" == *"Usage: grove summary"* ]]
}

@test "ls/status/health agree: untracked files are dirty, staleness is measured against the base" {
  local src="$TEST_TEMP_DIR/agree-src" i
  git init -q -b main "$src"
  git -C "$src" -c user.email=t@t.t -c user.name=T commit -q --allow-empty -m init
  git -C "$src" branch feat
  git -C "$src" checkout -q -b staging
  for i in 1 2 3 4 5 6; do
    git -C "$src" -c user.email=t@t.t -c user.name=T commit -q --allow-empty -m "c$i"
  done
  git clone -q --bare "$src" "$HERD_ROOT/app.git"
  git --git-dir="$HERD_ROOT/app.git" config remote.origin.fetch '+refs/heads/*:refs/remotes/origin/*'
  git --git-dir="$HERD_ROOT/app.git" fetch -q origin
  git --git-dir="$HERD_ROOT/app.git" worktree add -q "$HERD_ROOT/app-worktrees/feat" feat
  git -C "$HERD_ROOT/app-worktrees/feat" branch -q -u origin/feat
  touch "$HERD_ROOT/app-worktrees/feat/.env"
  printf 'GROVE_STALE_THRESHOLD=3\n' > "$HERD_ROOT/app.git/.groveconfig"

  run --separate-stderr zsh -c "HERD_ROOT='$HERD_ROOT' NO_COLOR=1 zsh '$GROVE_SCRIPT' ls app --json"
  [ "$status" -eq 0 ]
  echo "$output" | python3 -c "
import json, sys
r = json.load(sys.stdin)[0]
assert r['dirty'] is True and r['stale'] is True and r['behind'] == 0, r
"
  run --separate-stderr zsh -c "HERD_ROOT='$HERD_ROOT' NO_COLOR=1 zsh '$GROVE_SCRIPT' status app --json"
  [ "$status" -eq 0 ]
  echo "$output" | python3 -c "
import json, sys
r = json.load(sys.stdin)[0]
assert r['dirty'] is True and r['changes'] == 1 and r['stale'] is True, r
"
  run --separate-stderr zsh -c "HERD_ROOT='$HERD_ROOT' NO_COLOR=1 zsh '$GROVE_SCRIPT' health app --json"
  [ "$status" -eq 0 ]
  echo "$output" | python3 -c "
import json, sys
w = json.load(sys.stdin)['worktrees'][0]
assert 'behind:6' in w['issues'] and 'changes:1' in w['issues'], w
"
}

@test "unknown flags use structured errors when json comes later" {
  run_grove health --invalid-option --json
  [ "$status" -ne 0 ]
  printf '%s' "$output" | python3 -c 'import json,sys; assert json.load(sys.stdin)["success"] is False'
}

@test "help places trust commands before flags and lists services switch" {
  run_grove --help
  [ "$status" -eq 0 ]
  [[ "$output" == *prune-plan*FLAGS* ]]
  [[ "$output" == *'horizon, logs, doctor, switch'* ]]
}

@test "config escapes protected branch patterns in JSON" {
  printf '%s\n' "PROTECTED_BRANCHES='main feature\"x'" > "$GROVE_CONFIG"
  run_grove config --json
  [ "$status" -eq 0 ]
  printf '%s' "$output" | python3 -c 'import json,sys; assert "feature\"x" in json.load(sys.stdin)["data"]["protected_branches"]'
}

@test "fetch can identify the repository of a detached worktree" {
  local seed="$TEST_TEMP_DIR/detached-seed" wt="$HERD_ROOT/app-worktrees/offline"
  git init -qb main "$seed"
  git -C "$seed" commit -qm init --allow-empty
  git clone -q --bare "$seed" "$HERD_ROOT/app.git"
  git --git-dir="$HERD_ROOT/app.git" worktree add -q --detach "$wt" main
  cd "$wt"
  run_grove fetch --json
  [ "$status" -eq 0 ]
}

@test "code accepts a configured editor with arguments and preserves the worktree path" {
  local seed="$TEST_TEMP_DIR/editor-seed" wt="$HERD_ROOT/space dir"
  git init -qb main "$seed"
  git -C "$seed" commit -qm init --allow-empty
  git clone -q --bare "$seed" "$HERD_ROOT/app.git"
  git --git-dir="$HERD_ROOT/app.git" worktree add -q "$wt" main
  cat > "$TEST_TEMP_DIR/editor" <<'STUB'
#!/bin/sh
printf '%s\n' "$@" > "$TEST_TEMP_DIR/editor-args"
STUB
  chmod +x "$TEST_TEMP_DIR/editor"
  printf 'DEFAULT_EDITOR="%s -n"\n' "$TEST_TEMP_DIR/editor" > "$GROVE_CONFIG"
  run_grove code app main
  [ "$status" -eq 0 ]
  [ "$(head -1 "$TEST_TEMP_DIR/editor-args")" = -n ]
  [ "$(tail -1 "$TEST_TEMP_DIR/editor-args")" = "$(cd "$wt" && pwd -P)" ]
}
