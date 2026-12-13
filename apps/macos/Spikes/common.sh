#!/bin/bash
# Shared helpers for the shell-driven spikes (S1, S3, S5, S7). Source it; needs the dev sshd
# (docker compose -f deploy/compose.dev.yml up -d --build sshd sshd-legacy).
set -u
SPIKES="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOSTBIN="$SPIKES/S1-askpass/.build/debug/askpass-host"
PASS=0 FAIL=0

build_askpass() {
  (cd "$SPIKES/S1-askpass" && swift build -q 2>&1 | grep -E "warning|error" ) && return 1
  [ -x "$HOSTBIN" ]
}

# Fresh 0700 temp dir under /tmp (short paths for sockets), removed by `cleanup`.
new_tmp() { T=$(mktemp -d /tmp/spk.XXXXXX); chmod 700 "$T"; }
cleanup() { [ -n "${T:-}" ] && rm -rf "$T"; }

# Base ssh options every spike uses: no user config, no user agent, private known_hosts, and
# IdentityFile=none: without it ssh probes ~/.ssh/id_* even with -F none and PubkeyAuthentication=no.
ssh_base() { # $1 = port, $2 = known_hosts file
  SSHO=(-F none -p "$1" -o UserKnownHostsFile="$2" -o GlobalKnownHostsFile=/dev/null
        -o StrictHostKeyChecking=ask -o IdentityAgent=none -o IdentityFile=none -o ConnectTimeout=5)
}

# run_host <rules-text> <ssh args...>: sets RC, OUT, ERR, LOG (paths), prints nothing.
run_host() {
  local rules="$1"; shift
  printf '%s' "$rules" > "$T/rules"; : > "$T/log"
  "$HOSTBIN" --rules "$T/rules" --log "$T/log" ${HOST_OPTS[@]+"${HOST_OPTS[@]}"} -- "$@" > "$T/out" 2> "$T/err"
  RC=$?
}

prompts() { grep -c '"kind":"prompt"' "$T/log"; }

check() { # check <name> <condition...>
  local name="$1"; shift
  if "$@"; then PASS=$((PASS + 1)); echo "PASS  $name"
  else FAIL=$((FAIL + 1)); echo "FAIL  $name (rc=${RC:-?})"; sed 's/^/      err: /' "$T/err" 2>/dev/null | head -5; fi
}

finish() { echo "---- $PASS passed, $FAIL failed"; [ "$FAIL" -eq 0 ]; }
