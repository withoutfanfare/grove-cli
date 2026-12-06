#!/bin/sh
# Shared by the standalone hooks and the compiled CLI. A site's name alone
# cannot prove who owns its certificate. Its Herd link must select this folder.
grove_herd_site() {
  python3 -I - "$1" "$2" "$3" "${HERD_CONFIG:-$HOME/Library/Application Support/Herd/config}" "${HERD_ROOT:-$HOME/Herd}" <<'PY'
import os
import re
import sys
from pathlib import Path

mode, name, folder, config, root = sys.argv[1:]
if not re.fullmatch(r"[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?)*", name):
    sys.exit("Invalid Herd site name")
if not os.path.isabs(folder):
    sys.exit("An absolute worktree path is required")
valet = Path(config) / "valet"
sites = valet / "Sites"
link = sites / name
def exists(path):
    try:
        path.lstat()
        return True
    except FileNotFoundError:
        return False
if exists(link):
    if mode != "owned" and not Path(folder).is_dir():
        sys.exit(f"Herd site '{name}' already has a link")
    if not link.is_symlink() or link.resolve() != Path(folder).resolve():
        sys.exit(f"Herd site '{name}' belongs to another path")
elif mode == "owned":
    sys.exit(f"No Herd link proves ownership of '{name}'")
else:
    domain = name + ".test"
    files = [valet / "Nginx" / domain, Path(root) / name]
    files += [valet / "Certificates" / (domain + "." + ext) for ext in ("crt", "key", "csr", "conf")]
    if any(exists(file) for file in files):
        sys.exit(f"Herd site '{name}' is occupied without a matching link")
    if mode == "claim":
        if not Path(folder).is_dir():
            sys.exit("Worktree folder is missing")
        sites.mkdir(parents=True, exist_ok=True)
        link.symlink_to(Path(folder).resolve())
PY
}
