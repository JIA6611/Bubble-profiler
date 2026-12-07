#!/usr/bin/env python3
"""Generate reports/phase1/review_manifest.json atomically.

Phase 1 variant of scripts/phase0/update_review_manifest.py. It uses the same
schema and atomic-write rules (AGENTS.md section 11.1) and extends the review
surface to Phase 1 sources, configs, data, and reports.

Usage:
  scripts/phase1/update_review_manifest.py \
      [--in-progress path1,path2] [--incomplete-logs path1,path2]

Paths are repository-relative.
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
OUT_PATH = REPO_ROOT / "reports" / "phase1" / "review_manifest.json"

INCLUDE_DIRS = [
    "docs/phase1",
    "scripts/phase1",
    "src/phase1",
    "tests/phase1",
    "configs/phase1",
    "data/phase1",
    "reports/phase1",
]
INCLUDE_FILES = ["README.md", "AGENTS.md", "CMakeLists.txt", ".gitignore"]

SKIP_DIR_NAMES = {"build", ".git", "__pycache__", ".venv", "venv"}
SKIP_RELATIVE = {"reports/phase1/review_manifest.json"}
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
        "phase": "phase1",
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
