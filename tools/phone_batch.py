#!/usr/bin/env python3
"""Run an explicit phone command batch through the shared Termux SSH runner.

The shared runner remains the single owner of SSH connection configuration.
This front end only supplies per-invocation commands, keeps the initial remote
context as the Termux user, and requires an explicit --root for su -c commands.
Logs are development evidence and always live under Terp/tmp/evidence.
"""

from __future__ import annotations

import argparse
import importlib.util
import re
import shlex
import sys
from datetime import datetime
from pathlib import Path
from types import ModuleType


THIS_FILE = Path(__file__).resolve()
TERP_ROOT = THIS_FILE.parents[2]
SHARED_RUNNER = TERP_ROOT / "Tools" / "ssh_batch_runnerPhoneTerumixUSER.py"
EVIDENCE_DIR = TERP_ROOT / "tmp" / "evidence" / "phone-batch"


def load_shared_runner() -> ModuleType:
    if not SHARED_RUNNER.is_file():
        raise RuntimeError(f"Shared phone runner is missing: {SHARED_RUNNER}")
    spec = importlib.util.spec_from_file_location("lsa_shared_phone_runner", SHARED_RUNNER)
    if spec is None or spec.loader is None:
        raise RuntimeError(f"Unable to load shared phone runner: {SHARED_RUNNER}")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def safe_name(value: str) -> str:
    result = re.sub(r"[^A-Za-z0-9._-]+", "-", value).strip(".-")
    return result or "phone-batch"


def write_line(handle, text: str = "") -> None:
    print(text, flush=True)
    handle.write(text + "\n")
    handle.flush()


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", help="Override the configured phone host for this invocation.")
    parser.add_argument("--port", type=int, help="Override the configured phone SSH port for this invocation.")
    parser.add_argument("--root", action="store_true", help="Run every command through su -c.")
    parser.add_argument("--timeout", type=int, default=120, help="Seconds allowed per command.")
    parser.add_argument("--name", default="phone-batch", help="Evidence-file name prefix.")
    parser.add_argument("--stop-on-error", action="store_true", help="Stop after the first failed command.")
    parser.add_argument("commands", nargs="+", help="One or more complete remote shell commands.")
    args = parser.parse_args()

    if args.timeout <= 0:
        parser.error("--timeout must be positive")
    if args.port is not None and not 1 <= args.port <= 65535:
        parser.error("--port must be between 1 and 65535")

    runner = load_shared_runner()
    EVIDENCE_DIR.mkdir(parents=True, exist_ok=True)
    stamp = datetime.now().strftime("%Y%m%d-%H%M%S")
    log_path = EVIDENCE_DIR / f"{stamp}-{safe_name(args.name)}.log"
    client = runner.paramiko.SSHClient()
    client.set_missing_host_key_policy(runner.paramiko.AutoAddPolicy())
    overall = 0

    with log_path.open("w", encoding="utf-8", newline="\n") as log:
        try:
            client.connect(
                hostname=args.host or runner.HOST,
                port=args.port or runner.PORT,
                username=runner.USERNAME,
                password=runner.PASSWORD,
                timeout=15,
                banner_timeout=15,
                auth_timeout=15,
                look_for_keys=False,
                allow_agent=False,
            )
            transport = client.get_transport()
            if transport is not None:
                transport.set_keepalive(20)
            write_line(log, f"connected as Termux user; root={args.root}")

            for index, command in enumerate(args.commands, start=1):
                remote_command = f"su -c {shlex.quote(command)}" if args.root else command
                write_line(log, f"\n[{index}/{len(args.commands)}] $ {remote_command}")
                code, stdout, stderr, timed_out = runner.run_command(
                    client=client,
                    command=remote_command,
                    timeout_seconds=args.timeout,
                    use_pty=False,
                )
                if stdout:
                    write_line(log, "[stdout]")
                    for line in stdout.rstrip("\n").splitlines():
                        write_line(log, line)
                if stderr:
                    write_line(log, "[stderr]")
                    for line in stderr.rstrip("\n").splitlines():
                        write_line(log, line)
                write_line(log, f"[result] exit={code} timed_out={timed_out}")
                if timed_out or code not in (0, None):
                    overall = 1
                    if args.stop_on_error:
                        break
        finally:
            client.close()
            write_line(log, f"evidence={log_path}")

    return overall


if __name__ == "__main__":
    raise SystemExit(main())
