#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

status=0

if grep -R '@import("zig_ble")' src --include='*.zig' | grep -v '^src/ble/' >/dev/null; then
  echo "zig_ble may only be imported from src/ble/" >&2
  status=1
fi

if grep -R '@import("websocket")' src --include='*.zig' | grep -v '^src/ws/' >/dev/null; then
  echo "websocket may only be imported from src/ws/" >&2
  status=1
fi

if grep -R '@import("pulselink_ws")' src --include='*.zig' >/dev/null; then
  echo "pulselink_ws must not be imported by the core graph" >&2
  status=1
fi

exit "$status"
