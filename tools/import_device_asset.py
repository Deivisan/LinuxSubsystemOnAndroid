#!/usr/bin/env python3
"""Import a verified, irreplaceable device runtime asset into canonical LSA.

The destination is always staged below Terp/tmp first, then atomically placed
below LSALIVE/source after its expected SHA-256 has matched. The staging copy
is retained as user-owned temporary evidence; this tool never deletes tmp.
"""

from __future__ import annotations

import argparse
import hashlib
import importlib.util
import json
import os
import posixpath
import stat
from datetime import datetime, timezone
from pathlib import Path


THIS_FILE = Path(__file__).resolve()
LSA_ROOT = THIS_FILE.parents[1]
TERP_ROOT = LSA_ROOT.parent
SOURCE_ROOT = LSA_ROOT / "source"
ALLOWED_REMOTE_PREFIXES = (
    "/data/local/linux/root/lsagpumediatek/",
    "/data/local/RootStart/tmp/extraction-tests/device-asset-import/",
)


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def load_phone_config():
    runner = TERP_ROOT / "Tools" / "ssh_batch_runnerPhoneTerumixUSER.py"
    spec = importlib.util.spec_from_file_location("lsa_phone_import", runner)
    if spec is None or spec.loader is None:
        raise RuntimeError(f"unable to load shared phone configuration: {runner}")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--remote", required=True)
    parser.add_argument("--destination", required=True)
    parser.add_argument("--sha256", required=True)
    parser.add_argument("--name", default="device-asset")
    args = parser.parse_args()

    remote = args.remote
    if not any(remote.startswith(prefix) for prefix in ALLOWED_REMOTE_PREFIXES) or ".." in Path(remote).parts:
        parser.error("remote path is outside the approved retained N6000 project")
    expected = args.sha256.lower()
    if len(expected) != 64 or any(char not in "0123456789abcdef" for char in expected):
        parser.error("--sha256 must be a lowercase SHA-256 digest")
    destination = Path(args.destination)
    if destination.is_absolute() or ".." in destination.parts:
        parser.error("destination must be a safe path relative to LSALIVE/source")
    target = (SOURCE_ROOT / destination).resolve()
    if not target.is_relative_to(SOURCE_ROOT):
        parser.error("destination escapes canonical source")

    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    stage = TERP_ROOT / "tmp" / "extraction-tests" / "device-asset-import" / stamp / destination
    evidence = TERP_ROOT / "tmp" / "evidence" / "device-asset-import" / f"{stamp}-{args.name}.json"
    stage.parent.mkdir(parents=True, exist_ok=True)
    evidence.parent.mkdir(parents=True, exist_ok=True)

    config = load_phone_config()
    client = config.paramiko.SSHClient()
    client.load_system_host_keys()
    client.set_missing_host_key_policy(config.paramiko.AutoAddPolicy())
    client.connect(
        hostname=config.HOST,
        port=config.PORT,
        username=config.USERNAME,
        password=config.PASSWORD,
        timeout=15,
        banner_timeout=15,
        auth_timeout=15,
        look_for_keys=False,
        allow_agent=False,
    )
    try:
        sftp = client.open_sftp()
        try:
            sftp.get(remote, str(stage))
        finally:
            sftp.close()
    finally:
        client.close()

    actual = sha256(stage)
    result = {
        "time_utc": datetime.now(timezone.utc).isoformat(),
        "remote": remote,
        "stage": str(stage),
        "destination": str(target),
        "expected_sha256": expected,
        "actual_sha256": actual,
        "installed": False,
    }
    if actual != expected:
        evidence.write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")
        raise RuntimeError(f"asset hash mismatch; preserved staged evidence: {stage}")

    target.parent.mkdir(parents=True, exist_ok=True)
    if target.exists():
        backup = TERP_ROOT / "tmp" / "backups" / "device-asset-import" / stamp / destination
        backup.parent.mkdir(parents=True, exist_ok=True)
        os.replace(target, backup)
        result["prior_asset_backup"] = str(backup)
    os.replace(stage, target)
    target.chmod(target.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
    result["installed"] = True
    evidence.write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(result, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
