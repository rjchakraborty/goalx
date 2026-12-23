#!/usr/bin/env bash
set -euo pipefail

usage() {
  echo "Usage: $0 <device-id> -- <command> [args...]" >&2
}

if [[ $# -lt 3 || "$2" != "--" || -z "$1" ]]; then
  usage
  exit 64
fi

device_id="$1"
shift 2

wait_seconds="${MAESTRO_DEVICE_LOCK_WAIT_SECONDS:-1800}"
poll_seconds="${MAESTRO_DEVICE_LOCK_POLL_SECONDS:-1}"

if [[ ! "$wait_seconds" =~ ^[0-9]+$ ]]; then
  echo "MAESTRO_DEVICE_LOCK_WAIT_SECONDS must be a non-negative integer." >&2
  exit 64
fi
if [[ ! "$poll_seconds" =~ ^([0-9]+([.][0-9]+)?|[.][0-9]+)$ ]] ||
  [[ "$poll_seconds" =~ ^0+([.]0+)?$ ]]; then
  echo "MAESTRO_DEVICE_LOCK_POLL_SECONDS must be greater than zero." >&2
  exit 64
fi
if ! command -v shlock >/dev/null 2>&1; then
  echo "Missing required command: shlock" >&2
  exit 127
fi

lock_root="${MAESTRO_DEVICE_LOCK_ROOT:-${TMPDIR:-/tmp}/goalx-maestro-device-locks}"
lock_key="$(printf '%s' "$device_id" | LC_ALL=C tr -c 'A-Za-z0-9_.-' '_')"
if [[ -z "$lock_key" ]]; then
  echo "Unable to derive a lock name from the device id." >&2
  exit 64
fi

umask 077
mkdir -p "$lock_root"
lock_file="$lock_root/$lock_key.lock"
lock_held=0

read_owner_pid() {
  local owner_pid=""
  if [[ -f "$lock_file" ]]; then
    IFS= read -r owner_pid < "$lock_file" || true
  fi
  printf '%s' "$owner_pid"
}

cleanup_lock() {
  local current_owner=""
  if [[ "$lock_held" -ne 1 ]]; then
    return
  fi

  current_owner="$(read_owner_pid)"
  if [[ "$current_owner" == "$$" ]]; then
    rm -f "$lock_file"
  fi
  lock_held=0
}

trap cleanup_lock EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

started_epoch="$(date +%s)"
wait_announced=0

# shlock creates the PID-bearing lock with link(2), verifies an existing owner
# with kill(2), and replaces dead-owner locks atomically.
while ! shlock -f "$lock_file" -p "$$"; do
  owner_pid="$(read_owner_pid)"
  now_epoch="$(date +%s)"
  if (( now_epoch - started_epoch >= wait_seconds )); then
    if [[ -n "$owner_pid" ]]; then
      echo "BLOCKED: Maestro device $device_id is locked by PID $owner_pid." >&2
    else
      echo "BLOCKED: Maestro device $device_id is locked; owner PID is not available." >&2
    fi
    exit 75
  fi

  if [[ "$wait_announced" -eq 0 ]]; then
    if [[ -n "$owner_pid" ]]; then
      echo "Waiting for Maestro device $device_id held by PID $owner_pid." >&2
    else
      echo "Waiting for Maestro device $device_id lock owner." >&2
    fi
    wait_announced=1
  fi
  sleep "$poll_seconds"
done

lock_held=1

# Give the protected child enough evidence to reject a forged or stale marker.
# Do not echo the command: Maestro arguments can contain private test values.
GOALX_MAESTRO_LOCKED_DEVICE="$device_id" \
GOALX_MAESTRO_LOCK_FILE="$lock_file" \
GOALX_MAESTRO_LOCK_OWNER_PID="$$" \
  "$@"
