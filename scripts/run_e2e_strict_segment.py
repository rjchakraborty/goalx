#!/usr/bin/env python3
"""
Run a strict, sequential E2E segment for GoalX.

Rules:
- Execute one case at a time
- Stop immediately on the first failure
- Do not advance to the next case until current case passes
- Persist detailed per-case logs and summary CSV
"""

from __future__ import annotations

import argparse
import csv
import json
import re
import subprocess
import sys
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Iterable, List

ROOT = Path(__file__).resolve().parents[1]
APP_TEST = ROOT / "integration_test" / "app_test.dart"
REPORT_DIR = ROOT / "build" / "reports"
LOG_DIR = REPORT_DIR / "e2e_strict_case_logs"
REPORT_CSV = REPORT_DIR / "e2e_strict_segment_report.csv"

SEGMENT_DEFAULT = [
    "AC-01: Create Bank Savings account with interest",
    "AC-02: Create Fixed Deposit with maturity date",
    "AC-03: Create Mutual Fund with returns projection",
    "AC-04: Create Piggy Bank (simplest account type)",
    "AC-05: Create Digital Wallet account",
    "AC-06: Attempt to create account with zero balance",
    "AC-07: Attempt to create account with negative balance",
    "AC-08: Create account with very large balance (1 crore+)",
    "AC-09: Create account with very long name (50+ characters)",
    "AC-10: Attempt to create account without selecting type",
    "AE-02: Edit account balance (increase)",
]


@dataclass
class CaseResult:
    case_name: str
    status: str
    duration_sec: float
    exit_code: int
    log_file: str


def run_cmd(cmd: List[str], cwd: Path | None = None) -> subprocess.CompletedProcess:
    return subprocess.run(
        cmd,
        cwd=str(cwd) if cwd else None,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        encoding="utf-8",
        errors="replace",
    )


def detect_first_device() -> str | None:
    proc = run_cmd(["flutter", "devices", "--machine"], cwd=ROOT)
    if proc.returncode != 0:
        return None
    try:
        devices = json.loads(proc.stdout)
        if not isinstance(devices, list) or not devices:
            return None

        def device_rank(device: dict) -> tuple[int, int, int]:
            target = str(device.get("targetPlatform", ""))
            emulator = bool(device.get("emulator", False))
            is_mobile = target in {"ios", "android"}
            return (
                0 if is_mobile else 1,
                0 if emulator else 1,
                0,
            )

        ranked = sorted(devices, key=device_rank)
        selected = ranked[0]
        return selected.get("id") or selected.get("name")
    except Exception:
        return None
    return None


def parse_cases(case_args: Iterable[str] | None) -> List[str]:
    if not case_args:
        return SEGMENT_DEFAULT
    parsed: List[str] = []
    for arg in case_args:
        parts = [p.strip() for p in arg.split(",") if p.strip()]
        parsed.extend(parts)
    return parsed


def safe_slug(name: str) -> str:
    slug = re.sub(r"[^a-zA-Z0-9_-]+", "_", name).strip("_")
    return slug[:160] if slug else "unnamed_case"


def write_report(results: List[CaseResult]) -> None:
    REPORT_DIR.mkdir(parents=True, exist_ok=True)
    with REPORT_CSV.open("w", newline="", encoding="utf-8") as f:
        writer = csv.writer(f)
        writer.writerow(["Case_Name", "Status", "Duration_Sec", "Exit_Code", "Log_File"])
        for item in results:
            writer.writerow([
                item.case_name,
                item.status,
                f"{item.duration_sec:.2f}",
                item.exit_code,
                item.log_file,
            ])


def main() -> int:
    parser = argparse.ArgumentParser(description="Run AC-01..AC-10 + AE-02 strictly one-by-one")
    parser.add_argument("--device", default=None, help="Flutter device id/name (auto-detect if omitted)")
    parser.add_argument(
        "--case",
        action="append",
        default=None,
        help="Case name to run (repeatable). Comma-separated values supported.",
    )
    parser.add_argument(
        "--from-case",
        default=None,
        help="Start from this case name in the selected list (inclusive).",
    )
    args = parser.parse_args()

    if not APP_TEST.exists():
        print(f"[ERROR] Missing test entrypoint: {APP_TEST}")
        return 2

    cases = parse_cases(args.case)
    if not cases:
        print("[ERROR] No cases to run")
        return 2

    if args.from_case:
        if args.from_case not in cases:
            print(f"[ERROR] --from-case not found in selected list: {args.from_case}")
            return 2
        start_index = cases.index(args.from_case)
        cases = cases[start_index:]

    device = args.device or detect_first_device()
    if not device:
        print("[ERROR] No Flutter device found. Connect/simulate a device and retry.")
        return 3

    REPORT_DIR.mkdir(parents=True, exist_ok=True)
    LOG_DIR.mkdir(parents=True, exist_ok=True)

    print(f"[INFO] Device: {device}")
    print(f"[INFO] Strict segment size: {len(cases)}")

    results: List[CaseResult] = []

    for index, case_name in enumerate(cases, start=1):
        print(f"\n[{index}/{len(cases)}] Running case: {case_name}")
        started = time.time()

        cmd = [
            "flutter",
            "test",
            str(APP_TEST),
            "-d",
            str(device),
            "--plain-name",
            case_name,
        ]
        proc = run_cmd(cmd, cwd=ROOT)
        duration = time.time() - started

        slug = safe_slug(case_name)
        log_file = LOG_DIR / f"{index:03d}_{slug}.log"
        log_file.write_text(proc.stdout, encoding="utf-8")

        status = "PASSED" if proc.returncode == 0 else "FAILED"
        print(f"    -> {status} ({duration:.1f}s)")

        result = CaseResult(
            case_name=case_name,
            status=status,
            duration_sec=duration,
            exit_code=proc.returncode,
            log_file=str(log_file.relative_to(ROOT)),
        )
        results.append(result)
        write_report(results)

        if proc.returncode != 0:
            print("[HALT] Strict mode: stopping at first failing case.")
            print(f"[HALT] Fix this case first, then rerun with --from-case \"{case_name}\"")
            print(f"[HALT] Log: {result.log_file}")
            return 1

    print("\n===== STRICT SEGMENT SUMMARY =====")
    print(f"Total:  {len(results)}")
    print("Passed: {0}".format(sum(1 for r in results if r.status == "PASSED")))
    print(f"Failed: {sum(1 for r in results if r.status == 'FAILED')}")
    print(f"Report: {REPORT_CSV.relative_to(ROOT)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
