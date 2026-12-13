#!/bin/bash
# S5: connection stages from `-v -E <log>`, the "authenticated" signal via LocalCommand,
# startup command typed afterwards, failure classification, keepalive on a dead network.
# Uses a throwaway sshd on 127.0.0.1:2225 (it gets paused and has sessions killed).
source "$(dirname "$0")/../common.sh"
build_askpass || { echo "build failed"; exit 1; }
new_tmp
C=termio-s5-sshd
trap 'docker unpause $C >/dev/null 2>&1; docker rm -f $C >/dev/null 2>&1; cleanup' EXIT
docker rm -f $C >/dev/null 2>&1
docker run -d --rm --name $C -p 127.0.0.1:2225:22 termio-dev-sshd:local >/dev/null
for _ in $(seq 50); do ssh-keyscan -p 2225 127.0.0.1 >/dev/null 2>&1 && break; sleep 0.2; done
HELPER="$SPIKES/S1-askpass/.build/debug/termio-askpass"
ssh_base 2225 "$T/kh"
SIG=(-o PermitLocalCommand=yes -o "LocalCommand=$HELPER --event authenticated")
NOPK=(-o PubkeyAuthentication=no)
ACCEPT=$'*\tcontinue connecting\tyes\n*\tpassword: $\ttermio-dev-pw\n'
stage_of() { # prints the stage markers found in a -v log, in order
  grep -oE "Connecting to |Connection established\.|Remote protocol version|Server host key:|Permanently added|is known and matches|Authentications that can continue: [a-z,-]+|Authenticated to .* using \"[a-z-]+\"|Entering interactive session\.|Exit status -?[0-9]+|Connection to .* closed by remote host|Timeout, server .* not responding" "$1"
}

# 1. Happy path with a PTY: stages, signal, startup command typed once.
HOST_OPTS=(--stdin-pipe --on-event 'authenticated=echo STARTUP-$((6*7)); exit 7\n')
run_host "$ACCEPT" "${SSHO[@]}" "${NOPK[@]}" -tt -v -E "$T/v.log" "${SIG[@]}" pw@127.0.0.1
HOST_OPTS=()
stage_of "$T/v.log" > "$T/stages"; sed 's/SHA256:.*/SHA256:<fp>/; s/^/      stage: /' "$T/stages"
check "remote exit status passes through (exit 7)" test "$RC" = 7
check "LocalCommand event arrives once, after auth" test "$(grep -c '"event":"authenticated"' "$T/log")" = 2
check "startup command ran exactly once" test "$(grep -c '^STARTUP-42' <(tr -d '\r' < "$T/out"))" = 1
check "log has every stage marker in order" bash -c "tr '\n' '|' < '$T/stages' | grep -qE \
'Connecting to \|Connection established.\|Remote protocol version\|Server host key:\|Permanently added\|.*Authenticated to .*Entering interactive session.\|Exit status 7'"
check "-E takes every log line; only the tty 'Connection to ... closed.' notice stays on stderr" \
  test "$(tr -d '\r' < "$T/err")" = "Connection to 127.0.0.1 closed."
check "ssh never probes ~/.ssh (IdentityFile=none)" bash -c "! grep -q '/\.ssh/' '$T/v.log'"

# 1b. -E into a FIFO the app reads (no log file on disk).
mkfifo "$T/fifo"; cat "$T/fifo" > "$T/fifo.out" & RD=$!
run_host $'*\tpassword: $\ttermio-dev-pw\n' "${SSHO[@]}" "${NOPK[@]}" -v -E "$T/fifo" pw@127.0.0.1 true
wait $RD
check "-E <fifo> works" test "$RC" = 0 && grep -q 'Authenticated to' "$T/fifo.out"

# 2. Failure classification: exit code is always 255; the log/stderr line says why.
classify() { # name, expected regex, rules, ssh args...
  local name="$1" re="$2" rules="$3"; shift 3
  rm -f "$T/f.log"; run_host "$rules" "${SSHO[@]}" "${NOPK[@]}" -v -E "$T/f.log" "$@"
  local line; line=$(cat "$T/f.log" "$T/err" | grep -E "$re" | head -1)
  check "$name -> 255 + '$line'" test "$RC" = 255 -a -n "$line"
}
classify "DNS failure" "Could not resolve hostname" "" pw@nonexistent.invalid true
# -p, like every -o option, is first-wins: build a fresh option list for another port.
ssh_base 2299 "$T/kh"
classify "connection refused" "connect to host .* Connection refused" "" pw@127.0.0.1 true
ssh_base 2225 "$T/kh"
classify "auth failed" "Permission denied \(" $'*\tpassword\twrong\n' pw@127.0.0.1 true
classify "auth cancelled" "Permission denied \(" $'*\tpassword\t!cancel\n' -o NumberOfPasswordPrompts=1 pw@127.0.0.1 true
# The "closed by remote host" notice is written to stderr (the PTY in the app), not to -E.
classify "closed by remote" "closed by remote host" "$ACCEPT" pw@127.0.0.1 \
  "sleep 0.5; pkill -KILL -u pw sshd; sleep 5"

docker pause $C >/dev/null
t0=$(date +%s)
classify "timeout (server frozen, banner never arrives)" "Connection timed out during banner exchange|Operation timed out" \
  "" -o ConnectTimeout=3 pw@127.0.0.1 true
echo "      took $(( $(date +%s) - t0 ))s with ConnectTimeout=3"
docker unpause $C >/dev/null

# 3. Keepalive: freeze the server mid-session.
( sleep 2; docker pause $C >/dev/null ) &
t0=$(date +%s)
classify "network drop mid-session (ServerAlive 2s x 2)" "Timeout, server .* not responding" "$ACCEPT" \
  -o ServerAliveInterval=2 -o ServerAliveCountMax=2 pw@127.0.0.1 "sleep 60"
echo "      detected after $(( $(date +%s) - t0 ))s (2s pause + ~interval*(count+1))"
docker unpause $C >/dev/null

# 4. Normal remote exit 255 vs ssh failure 255: tell apart by "Authenticated to" + "Exit status".
run_host "$ACCEPT" "${SSHO[@]}" "${NOPK[@]}" -v -E "$T/x.log" pw@127.0.0.1 "exit 255"
check "remote 'exit 255' is distinguishable: log has 'Exit status 255'" \
  test "$RC" = 255 && grep -q 'Exit status 255' "$T/x.log"

# 5. A second tab multiplexed over an existing master: does LocalCommand still fire?
CTL="$T/c"
run_host "$ACCEPT" "${SSHO[@]}" "${NOPK[@]}" -o ControlMaster=yes -o ControlPersist=30 -o "ControlPath=$CTL" -fN pw@127.0.0.1
run_host "" "${SSHO[@]}" "${NOPK[@]}" -o ControlMaster=auto -o "ControlPath=$CTL" -v -E "$T/m.log" "${SIG[@]}" pw@127.0.0.1 "echo MUX"
check "mux client: no prompts, no LocalCommand event -> app treats 'auto-mux: Trying existing master' as authenticated" \
  test "$RC" = 0 -a "$(prompts)" = 0 -a "$(grep -c '"event"' "$T/log")" = 0 && grep -q 'auto-mux: Trying existing master' "$T/m.log"
ssh "${SSHO[@]}" -o "ControlPath=$CTL" -O exit pw@127.0.0.1 2>/dev/null
finish
