#!/usr/bin/env python3
"""Generate reports/phase0/review_manifest.json atomically.

Part of the Live Independent Review Protocol (AGENTS.md section 11.1).
The manifest lets the independent reviewer verify exactly which files make up
the current working-tree snapshot, with SHA256 sums, and which files are still
being written.

Usage:
  scripts/phase0/update_review_manifest.py \
      [--in-progress path1,path2] [--incomplete-logs path1,path2]

Paths are repository-relative. The output is written to a temporary file in the
same directory and renamed into place, so a reviewer never sees a partial file.
"""

from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
import os
import subprocess
import tempfile
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
OUT_PATH = REPO_ROOT / "reports" / "phase0" / "review_manifest.json"

# Directories whose contents are part of the reviewable snapshot.
INCLUDE_DIRS = [
    "docs",
    "scripts",
    "src",
    "tests",
    "data/phase0/processed",
    "reports/phase0",
]
INCLUDE_FILES = ["README.md", "AGENTS.md", "CMakeLists.txt", ".gitignore"]

# Never include build outputs, VCS data, or the manifest itself.
SKIP_DIR_NAMES = {"build", ".git", "__pycache__", ".venv", "venv"}
SKIP_RELATIVE = {"reports/phase0/review_manifest.json"}

# Guard against accidentally hashing huge artifacts.
MAX_SIZE_BYTES = 20 * 1024 * 1024


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def iter_reviewable_files() -> list[Path]:
    files: list[Path] = []
    for name in INCLUDE_FILES:
        candidate = REPO_ROOT / name
        if candidate.is_file():
            files.append(candidate)
    for rel_dir in INCLUDE_DIRS:
        base = REPO_ROOT / rel_dir
        if not base.is_dir():
            continue
        for root, dirs, names in os.walk(base):
            dirs[:] = sorted(d for d in dirs if d not in SKIP_DIR_NAMES)
            for name in sorted(names):
                path = Path(root) / name
                rel = path.relative_to(REPO_ROOT).as_posix()
                if rel in SKIP_RELATIVE:
                    continue
                if path.is_file():
                    files.append(path)
    return sorted(set(files))


def git_output(*args: str) -> str:
    try:
        result = subprocess.run(
            ["git", "-C", str(REPO_ROOT), *args],
            check=True,
            capture_output=True,
            text=True,
        )
        return result.stdout.strip()
    except (subprocess.CalledProcessError, FileNotFoundError):
        return ""


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--in-progress", default="")
    parser.add_argument("--incomplete-logs", default="")
    args = parser.parse_args()

    in_progress = [p.strip() for p in args.in_progress.split(",") if p.strip()]
    incomplete_logs = [p.strip() for p in args.incomplete_logs.split(",") if p.strip()]

    entries: dict[str, dict] = {}
    oversized: list[str] = []
    for path in iter_reviewable_files():
        rel = path.relative_to(REPO_ROOT).as_posix()
        size = path.stat().st_size
        if size > MAX_SIZE_BYTES:
            oversized.append(rel)
            continue
        status = "in_progress" if rel in in_progress else "complete"
        entries[rel] = {
            "sha256": sha256(path),
            "size_bytes": size,
            "status": status,
        }

    manifest = {
        "schema": "bubblescope.review_manifest.v1",
        "generated_at": dt.datetime.now().astimezone().isoformat(timespec="seconds"),
        "host": os.uname().nodename,
        "branch": git_output("rev-parse", "--abbrev-ref", "HEAD"),
        "head_commit": git_output("rev-parse", "HEAD"),
        "head_subject": git_output("log", "-1", "--pretty=%s"),
        "worktree_dirty": bool(git_output("status", "--porcelain")),
        "files": entries,
        "files_in_progress": in_progress,
        "incomplete_logs": incomplete_logs,
        "oversized_files_skipped": oversized,
    }

    OUT_PATH.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(
        dir=str(OUT_PATH.parent), prefix=".review_manifest.", suffix=".tmp"
    )
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            json.dump(manifest, handle, indent=2, sort_keys=True)
            handle.write("\n")
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(tmp_name, OUT_PATH)
    except BaseException:
        try:
            os.unlink(tmp_name)
        except FileNotFoundError:
            pass
        raise

    print(f"wrote {OUT_PATH.relative_to(REPO_ROOT)} ({len(entries)} files)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
