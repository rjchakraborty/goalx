#!/usr/bin/env python3
"""Reset a disposable Android emulator and restore its App Check debug UUID.

The registered UUID is accepted only through APP_CHECK_DEBUG_TOKEN. It is
streamed to the app's private storage and is never included in an adb argument
or printed. This helper is intentionally limited to a debuggable app on the
primary user of an Android emulator.
"""

from __future__ import annotations

import argparse
import base64
import hmac
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys


DEFAULT_PACKAGE = "com.goal.finance"
DEFAULT_APP_NAME = "[DEFAULT]"
DEBUG_SECRET_KEY = "com.google.firebase.appcheck.debug.DEBUG_SECRET"
PREFS_PREFIX = "com.google.firebase.appcheck.debug.store."
# StorageHelper bytecode and DebugAppCheckProvider's persistence-key/read path
# were reviewed for these exact SDK artifacts. Unknown versions fail closed.
SUPPORTED_FIREBASE_APPCHECK_DEBUG_VERSIONS = frozenset({"18.0.0", "20.0.0"})
PACKAGE_PATTERN = re.compile(r"[A-Za-z][A-Za-z0-9_]*(?:\.[A-Za-z][A-Za-z0-9_]*)+")
UUID_PATTERN = re.compile(
    r"[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-"
    r"[89ab][0-9a-f]{3}-[0-9a-f]{12}"
)


class PreparationError(RuntimeError):
    """A safe, non-secret Android preparation failure."""


def _run(
    command: list[str],
    *,
    child_environment: dict[str, str],
    input_bytes: bytes | None = None,
    cwd: Path | None = None,
) -> subprocess.CompletedProcess[bytes]:
    try:
        return subprocess.run(
            command,
            input=input_bytes,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            env=child_environment,
            cwd=cwd,
            check=False,
        )
    except OSError as error:
        raise PreparationError("Could not start a required preparation tool.") from error


def _require_success(
    result: subprocess.CompletedProcess[bytes], message: str
) -> bytes:
    if result.returncode != 0:
        raise PreparationError(message)
    return result.stdout


def _base64url_no_padding(value: str) -> str:
    return base64.urlsafe_b64encode(value.encode("utf-8")).decode("ascii").rstrip("=")


def _load_mobile_sdk_app_id(config_path: Path, package: str) -> str:
    try:
        config = json.loads(config_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as error:
        raise PreparationError(
            "Could not read the Android Firebase configuration."
        ) from error

    for client in config.get("client", []):
        client_info = client.get("client_info", {})
        android_info = client_info.get("android_client_info", {})
        if android_info.get("package_name") == package:
            app_id = client_info.get("mobilesdk_app_id")
            if isinstance(app_id, str) and app_id:
                return app_id
    raise PreparationError(
        f"Firebase configuration has no Android client for {package}."
    )


def _preference_name(app_id: str) -> str:
    persistence_key = (
        f"{_base64url_no_padding(DEFAULT_APP_NAME)}+"
        f"{_base64url_no_padding(app_id)}"
    )
    return f"{PREFS_PREFIX}{persistence_key}.xml"


def _preference_payload(token: str) -> bytes:
    return (
        "<?xml version='1.0' encoding='utf-8' standalone='yes' ?>\n"
        "<map>\n"
        f'    <string name="{DEBUG_SECRET_KEY}">{token}</string>\n'
        "</map>\n"
    ).encode("ascii")


def _verify_sdk_contract(
    args: argparse.Namespace, child_environment: dict[str, str]
) -> None:
    result = _run(
        [
            str(args.gradlew),
            ":app:dependencyInsight",
            "--configuration",
            "debugRuntimeClasspath",
            "--dependency",
            "com.google.firebase:firebase-appcheck-debug",
            "--offline",
            "--console=plain",
        ],
        child_environment=child_environment,
        cwd=args.android_project,
    )
    if result.returncode != 0:
        raise PreparationError(
            "Could not resolve the offline Android App Check debug dependency."
        )
    dependency_output = (result.stdout + result.stderr).decode(
        "utf-8", errors="replace"
    )
    resolved_versions = set(
        re.findall(
            r"(?m)^com\.google\.firebase:firebase-appcheck-debug:"
            r"([0-9][^\s(]*)",
            dependency_output,
        )
    )
    if (len(resolved_versions) != 1 or
            not resolved_versions.issubset(SUPPORTED_FIREBASE_APPCHECK_DEBUG_VERSIONS)):
        raise PreparationError(
            "Resolved firebase-appcheck-debug does not match the reviewed "
            f"{', '.join(sorted(SUPPORTED_FIREBASE_APPCHECK_DEBUG_VERSIONS))} "
            "storage contracts."
        )


def prepare(args: argparse.Namespace) -> None:
    token = os.environ.get("APP_CHECK_DEBUG_TOKEN", "")
    if UUID_PATTERN.fullmatch(token) is None:
        raise PreparationError(
            "APP_CHECK_DEBUG_TOKEN must be one canonical lowercase UUID."
        )
    if not args.allow_app_data_reset:
        raise PreparationError(
            "Refusing to erase app data without --allow-app-data-reset."
        )
    if not args.device.startswith("emulator-"):
        raise PreparationError("Android App Check preparation is emulator-only.")
    if PACKAGE_PATTERN.fullmatch(args.package) is None:
        raise PreparationError("The Android package name is invalid.")

    app_id = _load_mobile_sdk_app_id(args.google_services, args.package)
    preference_name = _preference_name(app_id)
    preference_path = f"shared_prefs/{preference_name}"
    temporary_path = f"{preference_path}.tmp"
    payload = _preference_payload(token)

    # Do not copy the private UUID into adb or other child environments. The
    # only transfer is the seed command's stdin.
    child_environment = os.environ.copy()
    child_environment.pop("APP_CHECK_DEBUG_TOKEN", None)
    _verify_sdk_contract(args, child_environment)
    adb = [args.adb, "-s", args.device]

    qemu = _require_success(
        _run(
            [*adb, "shell", "getprop", "ro.kernel.qemu"],
            child_environment=child_environment,
        ),
        "Could not verify the Android device type.",
    ).decode("utf-8", errors="replace").strip()
    if qemu != "1":
        raise PreparationError("Android App Check preparation is emulator-only.")

    current_user = _require_success(
        _run(
            [*adb, "shell", "am", "get-current-user"],
            child_environment=child_environment,
        ),
        "Could not determine the Android user.",
    ).decode("utf-8", errors="replace").strip()
    if current_user != "0":
        raise PreparationError(
            "Android App Check preparation supports only emulator user 0."
        )

    _require_success(
        _run(
            [*adb, "shell", "pm", "path", args.package],
            child_environment=child_environment,
        ),
        "The GoalX debug app is not installed.",
    )
    _require_success(
        _run(
            [*adb, "shell", "run-as", args.package, "true"],
            child_environment=child_environment,
        ),
        "The installed GoalX app is not debuggable with run-as access.",
    )

    clear_result = _run(
        [*adb, "shell", "pm", "clear", "--user", "0", args.package],
        child_environment=child_environment,
    )
    clear_output = _require_success(
        clear_result, "Android rejected the GoalX app-data reset."
    ).decode("utf-8", errors="replace").strip()
    if clear_output != "Success":
        raise PreparationError("Android did not confirm the GoalX app-data reset.")

    remote_script = (
        "umask 077; "
        "mkdir -p shared_prefs && "
        f"cat > {shlex.quote(temporary_path)} && "
        f"chmod 600 {shlex.quote(temporary_path)} && "
        f"mv {shlex.quote(temporary_path)} {shlex.quote(preference_path)}"
    )
    remote_command = (
        f"run-as {shlex.quote(args.package)} sh -c {shlex.quote(remote_script)}"
    )
    _require_success(
        _run(
            [*adb, "shell", "-T", remote_command],
            child_environment=child_environment,
            input_bytes=payload,
        ),
        "Could not seed the private Android App Check preference.",
    )

    verify_result = _run(
        [
            *adb,
            "shell",
            "-T",
            "run-as "
            f"{shlex.quote(args.package)} cat {shlex.quote(preference_path)}",
        ],
        child_environment=child_environment,
    )
    if verify_result.returncode != 0 or not hmac.compare_digest(
        verify_result.stdout, payload
    ):
        raise PreparationError(
            "Android App Check preference verification failed after the reset."
        )

    print(
        "PASS: reset GoalX app data and restored the provided Android "
        f"App Check debug token on {args.device}."
    )


def _parse_args(argv: list[str]) -> argparse.Namespace:
    repo_root = Path(__file__).resolve().parent.parent
    parser = argparse.ArgumentParser(
        description=(
            "Reset a disposable GoalX Android emulator and privately restore "
            "the provided Firebase App Check debug UUID."
        )
    )
    parser.add_argument("--device", required=True, help="Android emulator serial")
    parser.add_argument("--package", default=DEFAULT_PACKAGE)
    parser.add_argument("--adb", default="adb", help=argparse.SUPPRESS)
    parser.add_argument(
        "--android-project",
        type=Path,
        default=repo_root / "android",
        help=argparse.SUPPRESS,
    )
    parser.add_argument(
        "--gradlew",
        type=Path,
        default=repo_root / "android" / "gradlew",
        help=argparse.SUPPRESS,
    )
    parser.add_argument(
        "--google-services",
        type=Path,
        default=repo_root / "android" / "app" / "google-services.json",
        help=argparse.SUPPRESS,
    )
    parser.add_argument(
        "--allow-app-data-reset",
        action="store_true",
        help="confirm that this disposable emulator's GoalX data may be erased",
    )
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    try:
        prepare(_parse_args(sys.argv[1:] if argv is None else argv))
    except PreparationError as error:
        print(f"FAIL: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
