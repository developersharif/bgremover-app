#!/usr/bin/env bash
# Runs a command without showing its output: this repository's logs are public and the source isn't.
# If it fails, only error messages and their file:line are shown, never lines of source code.
#   quiet.sh <name> <command> [args…]
set -uo pipefail
name="$1"; shift
log="$(mktemp)"
trap 'rm -f "$log"' EXIT
start=$SECONDS
"$@" >"$log" 2>&1
code=$?
if [ "$code" -eq 0 ]; then
  echo "$name: ok in $((SECONDS - start)) s"
  exit 0
fi
echo "::error::$name failed (exit code $code) after $((SECONDS - start)) s"
sed -E 's/\x1b\[[0-9;]*[A-Za-z]//g' "$log" \
  | grep -vE '^[[:space:]]*[0-9]*[[:space:]]*(\||│)' \
  | grep -E '^[[:space:]]*(error(\[E[0-9]+\])?:|Error:|error TS[0-9]+|-->|ERR_[A-Z_]+|E: |[0-9TZ:. -]*\[ERROR\]|failed to |Failed to )' \
  | cut -c1-300 | tail -n 40
exit "$code"
