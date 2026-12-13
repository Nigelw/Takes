#!/usr/bin/env bash
# Usage: bash scripts/build-debug.sh [--no-build]
# Builds the Debug app (unless --no-build), quits this build if it is running,
# then launches it. Other copies, such as /Applications/Takes.app, are left
# alone. A failed build prints the compiler errors and exits non-zero,
# leaving any running Takes alone and launching nothing.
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

  # grep exits 1 when there are no warnings; don't let pipefail end the script.
  warnings=$({ grep -E "(^|: )warning: " "$LOG" || true; } | sort -u | wc -l | tr -d ' ')
  echo "Build succeeded ($warnings warnings; full log: $LOG)."
fi

if [[ ! -d "$APP" ]]; then
  echo "ERROR: $APP not found. Build it first (run without --no-build)." >&2
  exit 1
fi

# Only this build's process counts. An installed copy (/Applications/Takes.app)
# has the same name and bundle ID, so match the executable's full path.
EXE="$(cd "$APP/Contents/MacOS" && pwd)/Takes"

debug_pids() {
  ps -axo pid=,command= | awk -v exe="$EXE" '
    { pid = $1; sub(/^ *[0-9]+ /, "") }
    $0 == exe || index($0, exe " ") == 1 { print pid }'
}

# Quit this build if it is running, and wait for it to exit (up to 5 s).
pids=$(debug_pids)
if [[ -n "$pids" ]]; then
  kill $pids 2>/dev/null || true
  for i in $(seq 1 10); do
    [[ -z "$(debug_pids)" ]] && break
    sleep 0.5
  done
fi

echo "Launching $APP..."
# -n: launch this bundle even when another copy with the same bundle ID is
# running; without it, open may only bring that copy forward.
open -n "$APP"

# Wait until the process appears (up to 10 s)
for i in $(seq 1 20); do
  pids=$(debug_pids)
  if [[ -n "$pids" ]]; then
    echo "Takes is running (PID $(echo $pids))."
    exit 0
  fi
  sleep 0.5
done

echo "ERROR: Takes did not start within 10 seconds." >&2
exit 1
