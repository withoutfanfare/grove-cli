#!/bin/bash
# Run Laravel database migrations
#
# Only runs for Laravel projects (artisan file exists).
# Skip by setting: GROVE_SKIP_MIGRATE=true

if [[ "${GROVE_SKIP_MIGRATE:-}" == "true" ]]; then
  echo "  Skipping migrations (GROVE_SKIP_MIGRATE=true)"
  exit 0
fi

if [[ ! -f "${GROVE_PATH}/artisan" ]]; then
  exit 0
fi

# A shared or ambiguous connection must never receive automatic migrations.
config="$(cd "$(dirname "$0")" && pwd)/../_lib/load-config.sh"
if [[ "${GROVE_SKIP_DB:-}" == true || ! -f "$config" ]]; then
  echo "  Skipping migrations because worktree database setup was skipped"
  exit 0
fi
host_override="${DB_HOST:-}"
source "$config"
if [[ "$DB_CREATE" != true || ! "${GROVE_DB_NAME:-}" =~ ^[a-zA-Z0-9_]+$ ||
      ! -f "$GROVE_PATH/.env" || -L "$GROVE_PATH/.env" ||
      -f "$GROVE_PATH/bootstrap/cache/config.php" ||
      -n "${APP_CONFIG_CACHE:-}${DB_URL:-}${DATABASE_URL:-}${DB_DATABASE:-}$host_override" ]] ||
    ! awk -v db="$GROVE_DB_NAME" '
      /^[[:space:]]*(export[[:space:]]+)?DB_DATABASE[[:space:]]*=/ {
        count++
        if ($0 != "DB_DATABASE=" db) unsafe=1
      }
      /^[[:space:]]*(export[[:space:]]+)?(DB_URL|DATABASE_URL|APP_CONFIG_CACHE)[[:space:]]*=/ { unsafe=1 }
      /^[[:space:]]*(export[[:space:]]+)?DB_HOST[[:space:]]*=/ && !/^DB_HOST=(127[.]0[.]0[.]1|localhost)$/ { unsafe=1 }
      END { exit (unsafe || count != 1) }
    ' "$GROVE_PATH/.env"; then
  echo "  Skipping migrations because the worktree database cannot be confirmed"
  exit 0
fi

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
if [[ ! -f "$SCRIPT_DIR/../_lib/php-runtime.sh" ]]; then
  echo "  PHP runtime helper not found - cannot run migrations safely"
  exit 1
fi
source "$SCRIPT_DIR/../_lib/php-runtime.sh"
PHP_BIN="$(grove_php_bin)" || { echo "  PHP not found - cannot run migrations"; exit 1; }

cd "$GROVE_PATH" || exit 0

echo "  Running migrations..."
if "$PHP_BIN" artisan migrate --force --no-interaction --quiet 2>&1; then
  echo "  Migrations complete"
  exit 0
else
  echo "  Migrations failed - run manually: $PHP_BIN artisan migrate"
  exit 1
fi
