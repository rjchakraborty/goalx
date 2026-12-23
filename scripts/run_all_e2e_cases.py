#!/usr/bin/env python3
"""
Run all GoalX Flutter integration E2E test cases individually.

- Discovers all `testWidgets('...')` names from comprehensive_e2e_flow_test.dart
- Runs each case with `flutter test ... --plain-name <case>`
- Stores per-case logs
- Writes summary CSV report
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
from typing import List


ROOT = Path(__file__).resolve().parents[1]
INTEGRATION_FILE = ROOT / "integration_test" / "comprehensive_e2e_flow_test.dart"
APP_TEST = ROOT / "integration_test" / "app_test.dart"
REPORT_DIR = ROOT / "build" / "reports"
LOG_DIR = REPORT_DIR / "e2e_case_logs"
REPORT_CSV = REPORT_DIR / "e2e_case_report.csv"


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

    raw = proc.stdout.strip()
    try:
        devices = json.loads(raw)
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
    except json.JSONDecodeError:
        return None

    return None


def discover_cases() -> List[str]:
    content = INTEGRATION_FILE.read_text(encoding="utf-8")
    names = re.findall(r"testWidgets\('([^']+)'", content)
    deduped: List[str] = []
    seen = set()
    for name in names:
        if name not in seen:
            deduped.append(name)
            seen.add(name)
    return deduped


def safe_slug(name: str) -> str:
    slug = re.sub(r"[^a-zA-Z0-9_-]+", "_", name).strip("_")
    return slug[:140] if slug else "unnamed_case"


def main() -> int:
    parser = argparse.ArgumentParser(description="Run all GoalX E2E integration test cases one-by-one")
    parser.add_argument("--device", default=None, help="Flutter device id/name (if omitted, auto-detect first)")
    parser.add_argument("--stop-on-fail", action="store_true", help="Stop immediately on first failing case")
    parser.add_argument("--limit", type=int, default=0, help="Run only first N cases (0 = all)")
    parser.add_argument(
        "--from-case",
        default=None,
        help="Start from this exact case name (inclusive)",
    )
    parser.add_argument(
        "--case-timeout-sec",
        type=int,
        default=420,
        help="Hard timeout per case in seconds (default: 420)",
    )
    args = parser.parse_args()

    if not APP_TEST.exists():
        print(f"[ERROR] Missing test entrypoint: {APP_TEST}")
        return 2
    if not INTEGRATION_FILE.exists():
        print(f"[ERROR] Missing integration file: {INTEGRATION_FILE}")
        return 2

    REPORT_DIR.mkdir(parents=True, exist_ok=True)
    LOG_DIR.mkdir(parents=True, exist_ok=True)

    cases = discover_cases()
    if not cases:
        print("[ERROR] No testWidgets cases found.")
        return 2

    if args.limit > 0:
        cases = cases[: args.limit]

    if args.from_case:
        if args.from_case not in cases:
            print(f"[ERROR] --from-case not found in discovered cases: {args.from_case}")
            return 2
        start_index = cases.index(args.from_case)
        cases = cases[start_index:]

    device = args.device or detect_first_device()
    if not device:
        print("[ERROR] No Flutter device found. Connect/simulate a device and retry.")
        return 3

    print(f"[INFO] Device: {device}")
    print(f"[INFO] Cases discovered: {len(cases)}")
    print(f"[INFO] Per-case timeout: {args.case_timeout_sec}s")

    results: List[CaseResult] = []

    for idx, case_name in enumerate(cases, start=1):
        print(f"\n[{idx}/{len(cases)}] Running: {case_name}")
        start = time.time()

        cmd = [
            "flutter",
            "test",
            str(APP_TEST),
            "-d",
            str(device),
            "--plain-name",
            case_name,
        ]
        timed_out = False
        timeout_output = ""
        try:
            proc = subprocess.run(
                cmd,
                cwd=str(ROOT),
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                text=True,
                encoding="utf-8",
                errors="replace",
                timeout=args.case_timeout_sec,
            )
        except subprocess.TimeoutExpired as exc:
            timed_out = True
            captured = exc.output if isinstance(exc.output, str) else ""
            timeout_output = (
                f"[TIMEOUT] Case exceeded {args.case_timeout_sec}s and was terminated.\n"
                f"Command: {' '.join(cmd)}\n\n"
                f"{captured}"
            )
            proc = subprocess.CompletedProcess(
                args=cmd,
                returncode=124,
                stdout=timeout_output,
            )

        duration = time.time() - start

        slug = safe_slug(case_name)
        log_file = LOG_DIR / f"{idx:03d}_{slug}.log"
        log_file.write_text(proc.stdout, encoding="utf-8")

        if timed_out:
            status = "TIMEOUT"
        else:
            status = "PASSED" if proc.returncode == 0 else "FAILED"
        print(f"    -> {status} ({duration:.1f}s)")

        results.append(
            CaseResult(
                case_name=case_name,
                status=status,
                duration_sec=duration,
                exit_code=proc.returncode,
                log_file=str(log_file.relative_to(ROOT)),
            )
        )

        if proc.returncode != 0 and args.stop_on_fail:
            print("[INFO] Stopping early due to --stop-on-fail")
            break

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

    total = len(results)
    passed = sum(1 for r in results if r.status == "PASSED")
    failed = total - passed
    print("\n===== E2E CASE RUN SUMMARY =====")
    print(f"Total:  {total}")
    print(f"Passed: {passed}")
    print(f"Failed: {failed}")
    print(f"Report: {REPORT_CSV.relative_to(ROOT)}")

    return 0 if failed == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
