#!/usr/bin/env bats
# url-generation.bats - Tests for url_for(), worktree_path_for(), and site_name_for()
#
# Tests URL, path, and site name generation for worktrees.
# These mirror the real implementations in lib/03-paths.sh.

load '../test-helper'

setup() {
  setup_test_environment
  # Reset subdomain for each test
  unset GROVE_URL_SUBDOMAIN
}

teardown() {
  teardown_test_environment
}

@test "site labels include the repo, full branch slug and original identity hash" {
  local branch label site
  while read -r branch label; do
    site="$(site_name_for my-app "$branch")"
    [[ "$site" =~ ^my-app-${label}-[0-9a-f]{12}$ ]]
    [ "$(worktree_path_for my-app "$branch")" = "$HERD_ROOT/my-app-worktrees/$site" ]
    [ "$(url_for my-app "$branch")" = "https://$site.test" ]
  done <<'CASES'
main main
master master
staging staging
develop develop
feature/login feature-login
feature/user/auth feature-user-auth
feature/dh/uat/build-test feature-dh-uat-build-test
bugfix/fix-login bugfix-fix-login
release/v1.2.3 release-v1-2-3
CASES
}

@test "site names honour the complete hostname budget and preserve identity when shortened" {
  local branch="long/feature/this-description-will-certifiably-need-truncating" plain site url
  plain="$(site_name_for a "$branch")"
  export GROVE_URL_SUBDOMAIN=charity-meals
  site="$(site_name_for a "$branch")"
  url="$(url_for a "$branch")"
  [ "$url" = "https://charity-meals.$site.test" ]
  local host="${url#https://}"
  [ "${#host}" -le 56 ]
  [ "${#site}" -lt "${#plain}" ]
  [ "${site##*-}" = "${plain##*-}" ]
  [ "$(worktree_path_for a "$branch")" = "$HERD_ROOT/a-worktrees/$site" ]
}

@test "an insufficient hostname budget refuses a new site" {
  export GROVE_MAX_HOSTNAME=15
  run worktree_path_for a b
  [ "$status" -ne 0 ]
}

@test "aliases preserve their branch identity and cannot collide" {
  local first second
  first="$(worktree_path_for a feature/one short)"
  second="$(worktree_path_for a feature/two short)"
  [[ "${first##*/}" =~ ^a-short-[0-9a-f]{12}$ ]]
  [ "$first" != "$second" ]
}


@test "legacy labels remain recognisable for protected and nested branches" {
  local branch
  for branch in main master staging; do
    [ "$(grove_naming legacy_site_name_for my-app "$branch")" = my-app ]
  done
  [ "$(grove_naming legacy_site_name_for my-app feature/user/auth)" = feature-user-auth ]
}

@test "one-character names form a valid site and empty subdomain omits the prefix" {
  export GROVE_URL_SUBDOMAIN=""
  local site
  site="$(site_name_for a b)"
  [[ "$site" =~ ^a-b-[0-9a-f]{12}$ ]]
  [ "$(url_for a b)" = "https://$site.test" ]
}
