#!/bin/bash
# Spike S4: build, then run the non-interactive self-tests against the dev sshd
# (127.0.0.1:2222, user pw). Opens a window briefly (no focus steal, no synthetic input).
# Exit 0 when every run passes. Screenshots: $S4_SHOTS (default: a temp dir).
set -uo pipefail
cd "$(dirname "$0")"
export S4_SHOTS="${S4_SHOTS:-$(mktemp -d -t s4-shots)}"
mkdir -p "$S4_SHOTS"

nc -z 127.0.0.1 2222 >/dev/null 2>&1 || { echo "dev sshd not reachable on 127.0.0.1:2222"; exit 1; }

swift build -c release 2>&1 | grep -E "warning:|error:" | grep -v "/checkouts/" && { echo "build produced warnings/errors"; exit 1; }
swift build -c release >/dev/null 2>&1 || { echo "build failed"; exit 1; }
BIN=.build/release/S4App

fail=0
run() { # label env...
  local label=$1; shift
  echo "== $label"
  env "$@" timeout 240 "$BIN" | tee /dev/stderr | grep -q "^S4 RESULT PASS" || { echo "!! $label failed"; fail=1; }
}
run "own pty, CoreGraphics, all tests" S4_PTY=own S4_METAL=0 S4_MODE=all
run "own pty, Metal, all tests"        S4_PTY=own S4_METAL=1 S4_MODE=all
run "LocalProcessTerminalView, CoreGraphics, all tests" S4_PTY=local S4_METAL=0 S4_MODE=all
run "LocalProcessTerminalView, Metal, heavy"            S4_PTY=local S4_METAL=1 S4_MODE=heavy

# Nothing we started may survive.
LEFT='S4App|S4PtyExec|UserKnownHostsFile=.*/s4-[0-9]+/known_hosts'
if pgrep -f "$LEFT" >/dev/null; then echo "!! leftover processes"; pkill -f "$LEFT"; fail=1; fi
echo "screenshots: $S4_SHOTS"
[ $fail -eq 0 ] && echo "S4 ALL PASS" || echo "S4 SOME FAILED"
exit $fail
