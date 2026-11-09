"""Stage selected LSA files as the Termux user, then atomically install them as root.

This intentionally accepts only the two project-owned launch trees.  Every
overwritten file is copied into a timestamped, in-tree rollback location and
the result records local and installed SHA-256 values without logging SSH
credentials.
"""
from __future__ import annotations

import argparse
import hashlib
import importlib.util
import json
import posixpath
import shlex
import stat
import sys
from datetime import datetime, timezone
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
ALLOWED_ROOTS = {
    "/data/local/RootStart",
    "/data/data/com.termux/files/home/NonRootStart",
}


def load_phone_config():
    spec = importlib.util.spec_from_file_location(
        "lsa_phone_config", ROOT / "Tools" / "ssh_batch_runnerPhoneTerumixUSER.py"
    )
    module = importlib.util.module_from_spec(spec)
    assert spec.loader is not None
    spec.loader.exec_module(module)
    return module


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for block in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def safe_relative(value: str) -> Path:
    candidate = Path(value)
    if candidate.is_absolute() or ".." in candidate.parts:
        raise ValueError(f"unsafe relative path: {value}")
    return candidate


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


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--host", help="Override the configured phone host for this invocation.")
    parser.add_argument("--port", type=int, help="Override the configured phone SSH port for this invocation.")
    parser.add_argument("--source-root", type=Path, required=True)
    parser.add_argument("--remote-root", required=True)
    parser.add_argument("--path", action="append", required=True, dest="paths")
    parser.add_argument("--executable", action="append", default=[])
    parser.add_argument("--name", default="capability-refactor-sync")
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()

    if args.port is not None and not 1 <= args.port <= 65535:
        parser.error("--port must be between 1 and 65535")

    source_root = args.source_root.resolve()
    remote_root = args.remote_root.rstrip("/")
    if remote_root not in ALLOWED_ROOTS:
        parser.error("remote root is outside the LSA-owned launch trees")
    if not source_root.is_dir():
        parser.error(f"source root is not a directory: {source_root}")

    requested = [safe_relative(item) for item in args.paths]
    executable = {safe_relative(item).as_posix() for item in args.executable}
    entries: list[dict[str, str | int]] = []
    for relative in requested:
        local = (source_root / relative).resolve()
        if not local.is_relative_to(source_root) or not local.is_file():
            parser.error(f"not a regular source file: {relative}")
        entries.append(
            {
                "relative": relative.as_posix(),
                "local": str(local),
                "sha256": sha256(local),
                "mode": 0o755 if relative.as_posix() in executable else 0o644,
            }
        )

    # A single deployment can stage both launch trees concurrently.  Include
    # microseconds so they never share and remove the same Termux staging
    # directory or installer script.
    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%S%fZ")
    result = {
        "time_utc": datetime.now(timezone.utc).isoformat(),
        "source_root": str(source_root),
        "remote_root": remote_root,
        "stage": f"/data/data/com.termux/files/home/.lsa-refactor-stage/{stamp}",
        "entries": entries,
        "dry_run": args.dry_run,
    }
    result_path = ROOT / "tmp" / "evidence" / "sync-phone" / f"{stamp}-{args.name}.json"
    result_path.parent.mkdir(parents=True, exist_ok=True)

    if args.dry_run:
        result_path.write_text(json.dumps(result, indent=2), encoding="utf-8")
        print(json.dumps(result, indent=2))
        return 0

    config = load_phone_config()
    client = config.paramiko.SSHClient()
    client.load_system_host_keys()
    client.set_missing_host_key_policy(config.paramiko.AutoAddPolicy())
    client.connect(
        hostname=args.host or config.HOST,
        port=args.port or config.PORT,
        username=config.USERNAME,
        password=config.PASSWORD,
        timeout=15,
        banner_timeout=15,
        auth_timeout=15,
        look_for_keys=False,
        allow_agent=False,
    )
    client.get_transport().set_keepalive(15)
    try:
        stage = result["stage"]
        sftp = client.open_sftp()
        try:
            sftp_mkdirs(sftp, stage)
            for entry in entries:
                remote_file = posixpath.join(stage, entry["relative"])
                sftp_mkdirs(sftp, posixpath.dirname(remote_file))
                sftp.put(entry["local"], remote_file)
        finally:
            sftp.close()

        backup_root = f"{remote_root}/tmp/backups/sync/{stamp}"
        if remote_root == "/data/data/com.termux/files/home/NonRootStart":
            owner_setup = (
                f"target_owner=$(stat -c '%u:%g' {shlex.quote(remote_root)})\n"
                "[ -n \"$target_owner\" ]"
            )
        else:
            owner_setup = "target_owner=0:0"
        script_lines = ["set -eu", owner_setup, f"mkdir -p {shlex.quote(backup_root)}"]
        for entry in entries:
            relative = entry["relative"]
            staged = posixpath.join(stage, relative)
            target = posixpath.join(remote_root, relative)
            backup = posixpath.join(backup_root, relative)
            script_lines.extend(
                [
                    f"mkdir -p {shlex.quote(posixpath.dirname(target))} {shlex.quote(posixpath.dirname(backup))}",
                    f"chown \"$target_owner\" {shlex.quote(posixpath.dirname(target))}",
                    f"if [ -e {shlex.quote(target)} ]; then cp -p {shlex.quote(target)} {shlex.quote(backup)}; fi",
                    f"cp {shlex.quote(staged)} {shlex.quote(target)}",
                    f"chown \"$target_owner\" {shlex.quote(target)}",
                    f"chmod {entry['mode']:o} {shlex.quote(target)}",
                    f"actual=$(/data/data/com.termux/files/usr/bin/sha256sum {shlex.quote(target)} | awk '{{print $1}}')",
                    f"[ \"$actual\" = {shlex.quote(entry['sha256'])} ]",
                ]
            )
        script_lines.append(f"rm -rf {shlex.quote(stage)}")
        script = "\n".join(script_lines)
        installer = posixpath.join(stage, ".install.sh")
        sftp = client.open_sftp()
        try:
            with sftp.file(installer, "w") as handle:
                handle.write(script)
        finally:
            sftp.close()
        # Do not interpolate the installer body into `su -c`: a second shell
        # would otherwise expand its verification variables before execution.
        command = "su -c " + shlex.quote("/system/bin/sh " + shlex.quote(installer))
        code, stdout, stderr, timed_out = config.run_command(client, command, 120, False)
        result.update({"exit_code": code, "timed_out": timed_out, "stdout": stdout, "stderr": stderr, "backup_root": backup_root})
        if code or timed_out:
            result_path.write_text(json.dumps(result, indent=2), encoding="utf-8")
            print(stderr, file=sys.stderr)
            return 1
        print(f"installed {len(entries)} files; rollback copies: {backup_root}")
    finally:
        client.close()

    result_path.write_text(json.dumps(result, indent=2), encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
