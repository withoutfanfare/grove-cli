#!/bin/bash
# Import database from a pre-configured SQL dump for this repo
#
# Looks for a gzipped SQL file at:
#   ~/Code/Worktree/{repo}/{repo}-db/{repo}.sql.gz
#
# This is useful for repos that need a baseline database with:
#   - Reference data
#   - Test users
#   - Sample content
#
# The import runs AFTER the database is created by the global hook.

# Define the source path
DB_DUMP="$HOME/Code/Worktree/${GROVE_REPO}/${GROVE_REPO}-db/${GROVE_REPO}.sql.gz"

if [[ ! -f "$DB_DUMP" ]]; then
  echo "  No database dump found at $DB_DUMP"
  echo "  Skipping import - database will be empty"
  exit 0
fi

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/../../_lib/load-config.sh" || exit 1
grove_validate_database_name "$GROVE_DB_NAME" || exit 1

if ! command -v mysql >/dev/null 2>&1; then
  echo "  MySQL client not found - cannot import database"
  exit 0
fi

# Build mysql command
mysql_cmd=(mysql -h "$DB_HOST" -P "$DB_PORT" -u "$DB_USER")
set -o pipefail

echo "  Importing database from $DB_DUMP..."

# Decompress and import
if gunzip -c "$DB_DUMP" | MYSQL_PWD="$DB_PASSWORD" "${mysql_cmd[@]}" "$GROVE_DB_NAME" 2>/dev/null; then
  echo "  Database imported successfully"
  exit 0
else
  echo "  Database import failed"
  echo "  Try manually: gunzip -c $DB_DUMP | mysql $GROVE_DB_NAME"
  exit 1
fi
