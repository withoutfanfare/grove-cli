"""Preserve Git-ignored files and verify the same snapshot just before removal."""
import gzip
import hashlib
import os
from pathlib import Path
import stat
import subprocess
import sys
import tarfile
import tempfile


def signature(path):
    info = path.lstat()
    return (info.st_dev, info.st_ino, info.st_mode, info.st_size, info.st_mtime_ns, info.st_ctime_ns)


def inventory(directory):
    output = subprocess.check_output(["git", "--no-optional-locks", "-C", directory, "ls-files",
                                      "--others", "--ignored", "--exclude-standard", "-z"])
    names = sorted(filter(None, output.split(b"\0")))
    digest = hashlib.sha256()
    files = {}
    for name in names:
        relative = Path(os.fsdecode(name))
        if relative.is_absolute() or ".." in relative.parts:
            raise ValueError("Unexpected path in ignored-file list")
        metadata = signature(directory / relative)
        if not (stat.S_ISREG(metadata[2]) or stat.S_ISLNK(metadata[2])):
            raise ValueError(f"Cannot archive special file or nested checkout: {relative}")
        files[relative] = metadata
        digest.update(name + b"\0" + repr(metadata).encode() + b"\0")
    return files, digest.hexdigest()


def receipt(digest, archive):
    # Bind the observation to the completed archive as well as the original files.
    metadata = signature(archive) if archive else ()
    return hashlib.sha256((digest + repr(metadata)).encode()).hexdigest()


def check_archive(archive, directory, files):
    found = set()
    with gzip.open(archive, "rb") as stream, tarfile.open(fileobj=stream, mode="r|") as saved:
        for entry in saved:
            name = Path(entry.name)
            if name not in files:
                continue  # Some systems also store filesystem metadata as separate entries.
            dev, inode, mode, size, *_ = files[name]
            if entry.islnk():
                target = Path(entry.linkname)
                valid = target in found and files[target][:2] == (dev, inode)
            elif stat.S_ISLNK(mode):
                valid = entry.issym() and entry.linkname == os.readlink(directory / name)
            else:
                valid = entry.isfile() and entry.size == size
            if not valid:
                raise ValueError(f"Recovery archive does not match {name}")
            found.add(name)
        while stream.read(1024 * 1024):
            pass  # Verify the gzip checksum even beyond tar's end marker.
    if found != files.keys():
        raise ValueError("Recovery archive is missing ignored files")


def main():
    action, worktree, *args = sys.argv[1:]
    directory = Path(worktree).resolve()
    files, digest = inventory(directory)
    if action == "verify":
        expected, path = args
        if receipt(digest, Path(path) if path else None) != expected:
            raise ValueError("Ignored files or their recovery archive changed. Check again before deleting.")
        return
    if action != "save":
        raise ValueError("Unknown recovery action")
    archive = None
    if files:
        recovery = (Path.home() / ".grove/recovery/ignored").resolve()
        if directory == recovery or directory in recovery.parents:
            raise ValueError("Recovery directory would be inside the worktree")
        recovery.mkdir(mode=0o700, parents=True, exist_ok=True)
        with tempfile.NamedTemporaryFile(dir=recovery, prefix=directory.name[:80] + "-", suffix=".tar.gz.partial", delete=False) as out:
            partial = Path(out.name)
            archive = partial.with_suffix("")
            try:
                # Prefix names and use NUL delimiters. Tar preserves symlinks without following them.
                subprocess.run(["tar", "-czf", "-", "--no-recursion", "--null", "-T", "-"],
                               cwd=directory, input=b"".join(b"./" + os.fsencode(name) + b"\0" for name in files),
                               stdout=out, check=True)
                os.fsync(out.fileno())
                check_archive(partial, directory, files)
                os.link(partial, archive)  # Publish a complete archive without replacing an older one.
            finally:
                partial.unlink()
        directory_fd = os.open(recovery, os.O_RDONLY)
        try:
            os.fsync(directory_fd)
        finally:
            os.close(directory_fd)
    print(receipt(digest, archive))
    if archive:
        print(archive)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, EOFError, tarfile.TarError, subprocess.SubprocessError) as error:
        sys.exit(f"Ignored-file recovery failed: {error}")
