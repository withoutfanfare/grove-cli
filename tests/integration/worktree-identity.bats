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

