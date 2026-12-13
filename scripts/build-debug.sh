#!/usr/bin/env bash
# Usage: bash scripts/build-debug.sh [--no-build]
# Builds the Debug app (unless --no-build), quits any running Takes, then
# launches the build. A failed build prints the compiler errors and exits
# non-zero, leaving any running Takes alone and launching nothing.
# Run from the Takes/ repo root.
set -euo pipefail

APP=".derived-data/Build/Products/Debug/Takes.app"
LOG=".derived-data/build-debug.log"

if [[ "${1:-}" != "--no-build" ]]; then
  echo "Building Takes..."
  mkdir -p .derived-data
  status=0
  xcodebuild \
    -project Takes.xcodeproj \
    -scheme Takes \
    -configuration Debug \
    -derivedDataPath .derived-data \
    build > "$LOG" 2>&1 || status=$?

  if [[ $status -ne 0 ]]; then
    # Compiler diagnostics start with the file path ("/path/File.swift:12:3:
    # error: ..."); tool errors start with "error:". Print each once.
    grep -E "(^|: )error: " "$LOG" | awk '!seen[$0]++' >&2 || true
    grep -E "^\*\* BUILD FAILED \*\*" "$LOG" >&2 || true
    echo "ERROR: build failed (xcodebuild exit $status); Takes was not launched." >&2
    echo "Full log: $LOG" >&2
    exit "$status"
  fi

  warnings=$(grep -E "(^|: )warning: " "$LOG" | sort -u | wc -l | tr -d ' ')
  echo "Build succeeded ($warnings warnings; full log: $LOG)."
fi

if [[ ! -d "$APP" ]]; then
  echo "ERROR: $APP not found. Build it first (run without --no-build)." >&2
  exit 1
fi

# Quit any running instance
pkill -x Takes 2>/dev/null || true
sleep 0.5

echo "Launching $APP..."
open "$APP"

# Wait until the process appears (up to 10 s)
for i in $(seq 1 20); do
  if pgrep -x Takes > /dev/null 2>&1; then
    echo "Takes is running (PID $(pgrep -x Takes))."
    exit 0
  fi
  sleep 0.5
done

echo "ERROR: Takes did not start within 10 seconds." >&2
exit 1
