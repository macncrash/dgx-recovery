#!/usr/bin/env python3
"""
build-overlay.py - Deterministically builds dgx-recovery.apkovl.tar.gz

Packages the overlay/ directory into a BusyBox-compatible USTAR .tar.gz archive
with root:root (0:0) ownership, exact POSIX permissions, OpenRC runlevel
symlinks, and zero macOS AppleDouble/xattr metadata.
"""

import argparse
import os
import stat
import sys
import tarfile
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
OVERLAY_DIR = REPO_ROOT / "overlay"
DEFAULT_OUT = REPO_ROOT / "build" / "dgx-recovery.apkovl.tar.gz"

EXECUTABLE_PREFIXES = (
    "usr/local/sbin/",
    "etc/local.d/",
)

# OpenRC symlinks to add inside the overlay archive
SYMLINKS = {
    "etc/runlevels/default/local": "/etc/init.d/local",
}


def get_mode(rel_path: str, is_dir: bool) -> int:
    if is_dir:
        return 0o755
    for prefix in EXECUTABLE_PREFIXES:
        if rel_path.startswith(prefix):
            return 0o755
    return 0o644


def add_dir_entry(tf: tarfile.TarFile, rel_path: str, added_dirs: set) -> None:
    parts = rel_path.strip("/").split("/")
    for i in range(1, len(parts) + 1):
        sub = "/".join(parts[:i])
        if sub and sub not in added_dirs:
            ti = tarfile.TarInfo(name=sub)
            ti.type = tarfile.DIRTYPE
            ti.mode = 0o755
            ti.uid = 0
            ti.gid = 0
            ti.uname = "root"
            ti.gname = "root"
            ti.mtime = 0
            tf.addfile(ti)
            added_dirs.add(sub)


def build_overlay(overlay_dir: Path, out_path: Path) -> None:
    if not overlay_dir.is_dir():
        sys.exit(f"ERROR: Overlay directory not found: {overlay_dir}")

    out_path.parent.mkdir(parents=True, exist_ok=True)
    added_dirs: set[str] = set()

    # Collect all files deterministically
    files: list[Path] = []
    for root, dirs, filenames in os.walk(overlay_dir):
        dirs.sort()
        filenames.sort()
        for name in filenames:
            if name in (".DS_Store",) or name.startswith("._"):
                continue
            files.append(Path(root) / name)

    with tarfile.open(out_path, mode="w:gz", format=tarfile.USTAR_FORMAT) as tf:
        for file_path in files:
            rel = file_path.relative_to(overlay_dir).as_posix()
            parent = Path(rel).parent.as_posix()
            if parent and parent != ".":
                add_dir_entry(tf, parent, added_dirs)

            data = file_path.read_bytes()
            ti = tarfile.TarInfo(name=rel)
            ti.size = len(data)
            ti.mode = get_mode(rel, is_dir=False)
            ti.uid = 0
            ti.gid = 0
            ti.uname = "root"
            ti.gname = "root"
            ti.mtime = 0
            with open(file_path, "rb") as f:
                tf.addfile(ti, f)

        # Add OpenRC symlinks
        for link_rel, target in sorted(SYMLINKS.items()):
            parent = Path(link_rel).parent.as_posix()
            if parent and parent != ".":
                add_dir_entry(tf, parent, added_dirs)
            ti = tarfile.TarInfo(name=link_rel)
            ti.type = tarfile.SYMTYPE
            ti.linkname = target
            ti.mode = 0o777
            ti.uid = 0
            ti.gid = 0
            ti.uname = "root"
            ti.gname = "root"
            ti.mtime = 0
            tf.addfile(ti)

    print(f"Built overlay: {out_path} ({out_path.stat().st_size} bytes)")


def main() -> None:
    parser = argparse.ArgumentParser(description="Build Alpine apkovl overlay archive")
    parser.add_argument(
        "-o",
        "--output",
        type=Path,
        default=DEFAULT_OUT,
        help=f"Output .apkovl.tar.gz path (default: {DEFAULT_OUT})",
    )
    args = parser.parse_args()
    build_overlay(OVERLAY_DIR, args.output)


if __name__ == "__main__":
    main()
