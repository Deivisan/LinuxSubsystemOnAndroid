"""Deploy the canonical LSA package to an explicitly selected rooted phone.

Connection credentials remain owned by the shared Termux SSH runner. This
tool accepts an endpoint override but never stores, accepts, or prints a
password. It stages the package as the Termux user, then performs the normal
root deployment script with either the full or framework-only mode.
"""
from __future__ import annotations

import argparse
import hashlib
import importlib.util
import json
import posixpath
import shlex
import sys
from datetime import datetime, timezone
from pathlib import Path


THIS_FILE = Path(__file__).resolve()
SOURCE_ROOT = THIS_FILE.parents[1]
TERP_ROOT = THIS_FILE.parents[2]
PACKAGE_ROOT = TERP_ROOT / "LSADeploy"
SHARED_RUNNER = TERP_ROOT / "Tools" / "ssh_batch_runnerPhoneTerumixUSER.py"
EVIDENCE_DIR = TERP_ROOT / "tmp" / "evidence" / "deploy-phone"
TERMUX_HOME = "/data/data/com.termux/files/home"

def load_phone_config():
    spec = importlib.util.spec_from_file_location("lsa_shared_phone_runner", SHARED_RUNNER)
    if spec is None or spec.loader is None:
        raise RuntimeError(f"Unable to load shared phone runner: {SHARED_RUNNER}")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for block in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def sftp_mkdirs(sftp, path: str) -> None:
    pending: list[str] = []
    current = path
    while current and current != "/":
        try:
            sftp.stat(current)
            break
        except OSError:
            pending.append(current)
            current = posixpath.dirname(current)
    for directory in reversed(pending):
        sftp.mkdir(directory)


def release_files() -> tuple[str, ...]:
    """Return every regular file in the sealed LSADeploy artifact.

    The release itself, rather than this development helper, owns its package
    checksum manifest.  Uploading every file keeps bootstrap helpers, app
    metadata, and documentation available when a phone runs deploy.sh from an
    arbitrary extracted directory.
    """
    if not PACKAGE_ROOT.is_dir():
        raise RuntimeError(
            f"LSADeploy is missing: {PACKAGE_ROOT}. Run tools/build_deploy_package.ps1 first."
        )
    return tuple(
        path.relative_to(PACKAGE_ROOT).as_posix()
        for path in sorted(PACKAGE_ROOT.rglob("*"))
        if path.is_file()
    )


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", required=True, help="Target phone host or IP address.")
    parser.add_argument("--port", required=True, type=int, help="Target phone SSH port.")
    parser.add_argument("--mode", choices=("full", "framework-only", "resume-rootfs"), required=True)
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()

    if not 1 <= args.port <= 65535:
        parser.error("--port must be between 1 and 65535")

    entries = []
    for relative in release_files():
        local = PACKAGE_ROOT / relative
        if not local.is_file():
            parser.error(f"required package member is missing: {relative}")
        entries.append({"path": relative, "sha256": sha256(local), "bytes": local.stat().st_size})

    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    stage = f"{TERMUX_HOME}/.lsa-refactor-stage/deploy-{stamp}"
    preserved_stage = f"/data/local/RootStart/tmp/package-deploy/{stamp}"
    result = {
        "time_utc": datetime.now(timezone.utc).isoformat(),
        "host": args.host,
        "port": args.port,
        "mode": args.mode,
        "stage": stage,
        "preserved_stage": preserved_stage,
        "entries": entries,
        "dry_run": args.dry_run,
    }
    EVIDENCE_DIR.mkdir(parents=True, exist_ok=True)
    result_path = EVIDENCE_DIR / f"{stamp}-{args.mode}.json"

    if args.dry_run:
        result_path.write_text(json.dumps(result, indent=2), encoding="utf-8")
        print(json.dumps(result, indent=2))
        return 0

    config = load_phone_config()
    client = config.paramiko.SSHClient()
    client.load_system_host_keys()
    client.set_missing_host_key_policy(config.paramiko.AutoAddPolicy())
    client.connect(
        hostname=args.host,
        port=args.port,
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
            for entry in entries:
                relative = entry["path"]
                remote = posixpath.join(stage, relative)
                sftp_mkdirs(sftp, posixpath.dirname(remote))
                sftp.put(str(PACKAGE_ROOT / relative), remote)
        finally:
            sftp.close()

        deploy = posixpath.join(stage, "deploy.sh")
        root_script = "\n".join(
            (
                "set -eu",
                f"chown -R 0:0 {shlex.quote(stage)}",
                f"chmod -R go-w {shlex.quote(stage)}",
                f"/system/bin/sh {shlex.quote(deploy)} {shlex.quote(args.mode)}",
                f"mkdir -p {shlex.quote(posixpath.dirname(preserved_stage))}",
                f"mv {shlex.quote(stage)} {shlex.quote(preserved_stage)}",
                f"chown -R 0:0 {shlex.quote(preserved_stage)}",
            )
        )
        command = "su -c " + shlex.quote("/system/bin/sh -c " + shlex.quote(root_script))
        # A clean ARMv7 deployment can legitimately spend several minutes in
        # rootfs preflight, bounded framework reports, and post-start health
        # checks.  The deployment is resumable and a full run must not be
        # severed merely because it exceeds a short interactive-command
        # timeout.  Framework-only remains deliberately shorter.
        command_timeout = 240 if args.mode == "framework-only" else 900
        code, stdout, stderr, timed_out = config.run_command(client, command, command_timeout, False)
        result.update({"exit_code": code, "timed_out": timed_out, "stdout": stdout, "stderr": stderr})
        result_path.write_text(json.dumps(result, indent=2), encoding="utf-8")
        if code or timed_out:
            print(stderr, file=sys.stderr)
            return 1
        print(f"deployed mode={args.mode}; package stage preserved at {preserved_stage}")
    finally:
        client.close()

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
