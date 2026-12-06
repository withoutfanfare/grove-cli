#!/bin/bash
# Unlink, unsecure site and clean up Herd configuration
#
# Removes the site link, SSL certificate, and nginx config for the site.
# If GROVE_URL contains a subdomain (e.g., api.feature-name.test),
# the subdomain site is also cleaned up.
#
# Respects configuration:
#   - HERD_CONFIG from config hierarchy (defaults to standard Herd location)

if ! command -v herd >/dev/null 2>&1; then
  exit 0
fi

# Load configuration (global -> project -> repo-specific)
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
if [[ -f "$SCRIPT_DIR/../_lib/load-config.sh" ]]; then
  source "$SCRIPT_DIR/../_lib/load-config.sh"
fi

# Default HERD_CONFIG if not set by config loader
HERD_CONFIG="${HERD_CONFIG:-$HOME/Library/Application Support/Herd/config}"

source "$SCRIPT_DIR/../_lib/herd-site.sh" || exit 1
site_name="${GROVE_PATH##*/}"

# Clean up Herd nginx configs and certificates
# This prevents nginx from failing due to stale configs
_cleanup_herd_site() {
  local domain="$1"
  local name="$2"

  grove_herd_site owned "$name" "$GROVE_PATH" || return 1
  herd unsecure "$name" >/dev/null 2>&1 || return 1
  grove_herd_site owned "$name" "$GROVE_PATH" || return 1

  # Remove nginx config
  local nginx_config="$HERD_CONFIG/valet/Nginx/$domain"
  [[ -f "$nginx_config" ]] && rm -f "$nginx_config" 2>/dev/null

  # Remove certificate files
  local cert_dir="$HERD_CONFIG/valet/Certificates"
  for ext in crt key csr conf; do
    [[ -f "$cert_dir/${domain}.${ext}" ]] && rm -f "$cert_dir/${domain}.${ext}" 2>/dev/null
  done

  # Remove the site symlink (unlink)
  local sites_dir="$HERD_CONFIG/valet/Sites"
  local site_link="$sites_dir/$name"
  [[ -L "$site_link" ]] && rm -f "$site_link" 2>/dev/null
}

_cleanup_herd_site "${site_name}.test" "$site_name" || exit 1
if [[ -n "${GROVE_URL_SUBDOMAIN:-}" ]]; then
  subdomain_site="${GROVE_URL_SUBDOMAIN}.${site_name}"
  _cleanup_herd_site "${subdomain_site}.test" "$subdomain_site" || exit 1
fi
