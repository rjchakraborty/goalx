#!/usr/bin/env python3
"""
Run full GoalX E2E suite once and generate per-case status CSV.

This avoids per-case rebuild overhead while still reporting each case result.
"""

from __future__ import annotations

import argparse
import csv
import json
import re
import subprocess
import sys
import time
from pathlib import Path
from typing import Dict, List

ROOT = Path(__file__).resolve().parents[1]
APP_TEST = ROOT / "integration_test" / "app_test.dart"
OUT_DIR = ROOT / "build" / "reports"
OUT_DIR.mkdir(parents=True, exist_ok=True)
LOG_FILE = OUT_DIR / "e2e_full_run.log"
CSV_FILE = OUT_DIR / "e2e_full_run_case_report.csv"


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


def detect_device() -> str | None:
    proc = run_cmd(["flutter", "devices", "--machine"], cwd=ROOT)
    if proc.returncode != 0:
        return None
    try:
        devices = json.loads(proc.stdout)
        if devices:
            return devices[0].get("id") or devices[0].get("name")
    except Exception:
        return None
    return None


def parse_cases(log_text: str) -> List[Dict[str, str]]:
    lines = log_text.splitlines()
    cases: List[Dict[str, str]] = []
    current_name = None

    test_re = re.compile(r"\[GoalX Test\]\s*│ TEST:\s*(.+)$")
    result_re = re.compile(r"\[GoalX Test\]\s*│\s*(✅|❌) Result:\s*(PASSED|FAILED)\s*\((\d+)ms\)")

    for line in lines:
        tm = test_re.search(line)
        if tm:
            current_name = tm.group(1).strip()
            continue

        rm = result_re.search(line)
        if rm and current_name:
            status = rm.group(2)
            duration_ms = rm.group(3)
            cases.append(
                {
                    "Case_Name": current_name,
                    "Status": status,
                    "Duration_ms": duration_ms,
                }
            )
            current_name = None

    return cases


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--device", default=None)
    args = parser.parse_args()

    if not APP_TEST.exists():
        print(f"[ERROR] Missing {APP_TEST}")
        return 2

    device = args.device or detect_device()
    if not device:
        print("[ERROR] No flutter device found")
        return 3

    print(f"[INFO] Running full E2E suite on device: {device}")
    start = time.time()
    proc = run_cmd(["flutter", "test", str(APP_TEST), "-d", device], cwd=ROOT)
    elapsed = time.time() - start

    LOG_FILE.write_text(proc.stdout, encoding="utf-8")
    cases = parse_cases(proc.stdout)

    with CSV_FILE.open("w", newline="", encoding="utf-8") as f:
        writer = csv.DictWriter(f, fieldnames=["Case_Name", "Status", "Duration_ms"])
        writer.writeheader()
        for row in cases:
            writer.writerow(row)

    passed = sum(1 for c in cases if c["Status"] == "PASSED")
    failed = sum(1 for c in cases if c["Status"] == "FAILED")

    print("\n===== FULL E2E RUN SUMMARY =====")
    print(f"Elapsed_sec: {elapsed:.1f}")
    print(f"Detected_cases: {len(cases)}")
    print(f"Passed: {passed}")
    print(f"Failed: {failed}")
    print(f"Raw_log: {LOG_FILE.relative_to(ROOT)}")
    print(f"Case_report: {CSV_FILE.relative_to(ROOT)}")

    # Return non-zero if flutter failed OR any failed cases
    if proc.returncode != 0 or failed > 0:
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
