#!/usr/bin/env bash
# Spike S2: load in-memory private keys into a private ssh-agent, never touching disk.
# Exits 0 when every check passes. Talks only to the dev sshd on 127.0.0.1:2222 (user `key`).
set -euo pipefail
unset SSH_AUTH_SOCK SSH_AGENT_PID SSH_ASKPASS DISPLAY
DOCKER="$(command -v docker)"
export PATH=/usr/bin:/bin:/usr/sbin:/sbin # system ssh/ssh-add/ssh-agent only

HERE="$(cd "$(dirname "$0")" && pwd)"
CONTAINER=termio-dev-sshd-1
PIDS=()
FAILS=0

pass() { printf 'PASS  %s\n' "$*"; }
fail() { printf 'FAIL  %s\n' "$*"; FAILS=$((FAILS + 1)); }
check() { local name="$1"; shift; if "$@"; then pass "$name"; else fail "$name"; fi; }

# --- build --------------------------------------------------------------------
swift build --package-path "$HERE" -c debug >/dev/null
BIN="$(swift build --package-path "$HERE" -c debug --show-bin-path)/s2agent"

# Short path: sun_path is 104 bytes and $TMPDIR (/var/folders/...) eats most of it.
T="$(mktemp -d /tmp/s2.XXXXXX)"
chmod 700 "$T"
mkdir -m 700 "$T/fx" "$T/ag" "$T/pub"

cleanup() {
    local pid
    for pid in "${PIDS[@]:-}"; do [ -n "$pid" ] && kill "$pid" 2>/dev/null || true; done
    for pid in "${PIDS[@]:-}"; do [ -n "$pid" ] && kill -9 "$pid" 2>/dev/null || true; done
    rm -rf "$T"
}
trap cleanup EXIT INT TERM

SSHOPTS=(-F none -p 2222 -o BatchMode=yes -o ConnectTimeout=5 -o IdentitiesOnly=yes
    -o UserKnownHostsFile="$T/known_hosts" -o GlobalKnownHostsFile=/dev/null
    -o StrictHostKeyChecking=accept-new -o LogLevel=ERROR)
login() { # login <sock> <pubfile>
    /usr/bin/ssh "${SSHOPTS[@]}" -o IdentityAgent="$1" -o IdentityFile="$2" key@127.0.0.1 true </dev/null 2>/dev/null
}
# Negative checks never hit sshd: failed auths trigger PerSourcePenalties (authfail:5s, min 15s)
# for the shared Docker source IP and would lock out every other client. Instead ask the agent
# to sign+verify offline (ssh-add -T) and expect failure.
unusable() { ! SSH_AUTH_SOCK="$1" ssh-add -T "$2" >/dev/null 2>&1; }
usable() { SSH_AUTH_SOCK="$1" ssh-add -T "$2" >/dev/null 2>&1; }
fp() { ssh-keygen -lf "$1" | awk '{print $2}'; }

# --- FIXTURE (simulates the vault; not part of the load path) -----------------
echo "== fixture: generate keys, read into memory, delete private files"
PP="$(openssl rand -hex 16)"
ssh-keygen -q -t ed25519 -N '' -C s2-ed25519 -f "$T/fx/ed25519"
ssh-keygen -q -t rsa -b 4096 -N '' -C s2-rsa4096 -f "$T/fx/rsa"
ssh-keygen -q -t ecdsa -b 256 -N '' -C s2-ecdsa256 -f "$T/fx/ecdsa"
ssh-keygen -q -t ed25519 -N "$PP" -C s2-ed25519-pp -f "$T/fx/edpp"
# bash 3.2 (macOS): no associative arrays -> KEY_<name> variables.
for k in ed25519 rsa ecdsa edpp; do
    eval "KEY_$k=\"\$(cat \"\$T/fx/\$k\")\""
    cp "$T/fx/$k.pub" "$T/pub/$k.pub"
done
cat "$T"/pub/*.pub | "$DOCKER" exec -i "$CONTAINER" authorize key
rm -rf "$T/fx" # from here on no private key file exists anywhere we created
# A distinctive line of each key body, used later to grep for leaks (never printed).
key() { local v="KEY_$1"; printf '%s\n' "${!v}"; }
LEAK=()
for k in ed25519 rsa ecdsa edpp; do LEAK+=("$(key "$k" | sed -n 3p)"); done

MARK="$T/marker"; touch "$MARK"; sleep 1
ls -la "$T" "$T/ag" >"$T/before.txt"

feed() { key "$1"; } # key bytes go only through pipes

# --- A: system ssh-agent + `ssh-add -` from stdin -------------------------------
echo "== A: ssh-agent -D + ssh-add - (stdin)"
SOCK="$T/ag/a.sock"
/usr/bin/ssh-agent -D -a "$SOCK" >/dev/null 2>&1 &
AGENT=$!; PIDS+=("$AGENT")
for _ in $(seq 50); do [ -S "$SOCK" ] && break; sleep 0.1; done
export SSH_AUTH_SOCK="$SOCK" # only ever our private agent
cd "$T/ag" # ssh-add looks for "(stdin)-cert.pub" in cwd after adding

for k in ed25519 rsa ecdsa; do
    ssh-add -D >/dev/null 2>&1
    check "A ssh-add - $k (rc 0)" bash -c "printf '%s\n' \"\$1\" | ssh-add -q -" _ "$(key $k)"
    check "A login $k" login "$SOCK" "$T/pub/$k.pub"
done

# Passphrase key: passphrase via askpass (script reads it from env, holds no secret).
cat >"$T/askpass" <<'EOF'
#!/bin/sh
printf 'arg=[%s] SSH_ASKPASS_PROMPT=[%s]\n' "$1" "${SSH_ASKPASS_PROMPT-<unset>}" >>"$S2_ASKPASS_LOG"
printf '%s\n' "$S2_PP"
EOF
chmod 700 "$T/askpass"
ssh-add -D >/dev/null 2>&1
check "A ssh-add - edpp via askpass (rc 0)" env SSH_ASKPASS="$T/askpass" SSH_ASKPASS_REQUIRE=force \
    S2_PP="$PP" S2_ASKPASS_LOG="$T/askpass.log" bash -c "printf '%s\n' \"\$1\" | ssh-add -q -" _ "$(key edpp)"
echo "      askpass saw: $(cat "$T/askpass.log")"
check "A login edpp" login "$SOCK" "$T/pub/edpp.pub"

# lsof while ssh-add is blocked reading stdin: fd 0 must be a PIPE, no REG key file.
ssh-add -D >/dev/null 2>&1
ssh-add -q - < <(feed ed25519; sleep 2) >/dev/null 2>&1 &
SA=$!
sleep 1
lsof -p "$SA" -a -d 0-20 >"$T/lsof-sshadd.txt" 2>/dev/null || true
wait "$SA"
echo "      lsof ssh-add fds: $(awk 'NR>1{print $4":"$5}' "$T/lsof-sshadd.txt" | tr '\n' ' ')"
check "A ssh-add stdin is a PIPE, no REG fd" bash -c \
    "awk 'NR>1 && \$4 ~ /^0/ {print \$5}' '$T/lsof-sshadd.txt' | grep -qx PIPE && ! awk 'NR>1{print \$5}' '$T/lsof-sshadd.txt' | grep -qx REG"

# Lifetime via ssh-add -t
ssh-add -D >/dev/null 2>&1
feed ecdsa | ssh-add -q -t 2 -
check "A -t 2: present" bash -c "ssh-add -l | grep -q s2-ecdsa256"
check "A -t 2: ssh-add -T sign+verify ok (sanity for the negative checks)" usable "$SOCK" "$T/pub/ecdsa.pub"
sleep 3
check "A -t 2: expired (ssh-add -l rc 1)" bash -c "ssh-add -l >/dev/null 2>&1; [ \$? -eq 1 ]"
check "A -t 2: key unusable (ssh-add -T)" unusable "$SOCK" "$T/pub/ecdsa.pub"

# Removal via ssh-add -D
feed rsa | ssh-add -q -
ssh-add -D >/dev/null 2>&1
check "A ssh-add -D: empty" bash -c "ssh-add -l >/dev/null 2>&1; [ \$? -eq 1 ]"
check "A ssh-add -D: key unusable (ssh-add -T)" unusable "$SOCK" "$T/pub/rsa.pub"

lsof -p "$AGENT" >"$T/lsof-agent.txt" 2>/dev/null || true
check "A agent holds no regular file outside /usr,/System" bash -c \
    "! awk 'NR>1 && \$5==\"REG\"{print \$9}' '$T/lsof-agent.txt' | grep -vE '^/(usr|System|private/var/db/dyld)/' | grep -q ."

# --- B: Swift agent-protocol client --------------------------------------------
echo "== B: Swift client (ADD_IDENTITY / ADD_ID_CONSTRAINED / REMOVE_ALL)"
for k in ed25519 rsa ecdsa; do
    "$BIN" "$SOCK" remove-all >/dev/null
    check "B parse $k fingerprint == ssh-keygen" \
        bash -c "[ \"\$(printf '%s\n' \"\$1\" | '$BIN' parse | awk '{print \$2}')\" = '$(fp "$T/pub/$k.pub")' ]" _ "$(key $k)"
    check "B add $k" bash -c "printf '%s\n' \"\$1\" | '$BIN' '$SOCK' add >/dev/null" _ "$(key $k)"
    check "B agent lists $k" bash -c "'$BIN' '$SOCK' list | grep -q '$(fp "$T/pub/$k.pub")'"
    check "B login $k" login "$SOCK" "$T/pub/$k.pub"
done
set +e; feed edpp | "$BIN" "$SOCK" add 2>"$T/edpp.err" >/dev/null; RC=$?; set -e
echo "      encrypted key: rc=$RC $(cat "$T/edpp.err")"
check "B encrypted key rejected with rc 3" test "$RC" -eq 3

"$BIN" "$SOCK" remove-all >/dev/null
feed ed25519 | "$BIN" "$SOCK" add 2 >/dev/null
check "B constrained lifetime=2: login ok" login "$SOCK" "$T/pub/ed25519.pub"
sleep 3
check "B lifetime expired: list empty" bash -c "[ -z \"\$('$BIN' '$SOCK' list)\" ]"
check "B lifetime expired: key unusable (ssh-add -T)" unusable "$SOCK" "$T/pub/ed25519.pub"

feed rsa | "$BIN" "$SOCK" add >/dev/null
feed ecdsa | "$BIN" "$SOCK" add >/dev/null
feed rsa | "$BIN" "$SOCK" remove >/dev/null
check "B REMOVE_IDENTITY rsa: key unusable (ssh-add -T)" unusable "$SOCK" "$T/pub/rsa.pub"
check "B ecdsa still loaded" login "$SOCK" "$T/pub/ecdsa.pub"
"$BIN" "$SOCK" remove-all >/dev/null
check "B REMOVE_ALL: list empty" bash -c "[ -z \"\$('$BIN' '$SOCK' list)\" ]"
check "B REMOVE_ALL: key unusable (ssh-add -T)" unusable "$SOCK" "$T/pub/ecdsa.pub"

kill "$AGENT"; wait "$AGENT" 2>/dev/null || true
check "A/B SIGTERM: agent unlinks its socket" test ! -e "$SOCK"
unset SSH_AUTH_SOCK

# --- C: lifecycle when the parent ("app") dies --------------------------------------
echo "== C: lifecycle"
# C1: -D agent as a child of a fake app that is SIGKILLed.
S1="$T/ag/c1.sock"
bash -c '/usr/bin/ssh-agent -D -a "$1" >/dev/null 2>&1 & echo $! >"$2"; exec sleep 600' _ "$S1" "$T/c1.pid" &
APP=$!; PIDS+=("$APP")
for _ in $(seq 50); do [ -S "$S1" ] && break; sleep 0.1; done
C1=$(cat "$T/c1.pid"); PIDS+=("$C1")
kill -9 "$APP"; wait "$APP" 2>/dev/null || true; sleep 2
check "C1 -D agent survives parent SIGKILL (orphan, ppid=$(ps -o ppid= -p "$C1" | tr -d ' '))" kill -0 "$C1"
check "C1 socket still present" test -S "$S1"
kill -9 "$C1"; sleep 0.5
check "C1 agent SIGKILL leaves stale socket file" test -S "$S1"
/usr/bin/ssh-agent -D -a "$S1" >"$T/c1b.log" 2>&1 &
C1B=$!; PIDS+=("$C1B"); sleep 1
check "C1 new agent on stale path exits (must unlink first): $(head -1 "$T/c1b.log")" bash -c "! kill -0 $C1B 2>/dev/null"
rm -f "$S1"

# C2: command mode. App holds the write end of a pipe; agent's parent is `cat` on the read end.
# App death -> pipe EOF -> cat exits -> agent sees getppid() change (checked every 10 s) -> exits + unlinks.
S2="$T/ag/c2.sock"
bash -c 'exec 7> >(exec /usr/bin/ssh-agent -a "$1" /bin/sh -c "echo \$SSH_AGENT_PID >\"$2\"; exec cat >/dev/null")
         exec sleep 600' _ "$S2" "$T/c2.pid" &
APP=$!; PIDS+=("$APP")
for _ in $(seq 50); do [ -S "$S2" ] && [ -s "$T/c2.pid" ] && break; sleep 0.1; done
C2=$(cat "$T/c2.pid"); PIDS+=("$C2")
feed ed25519 | "$BIN" "$S2" add >/dev/null
check "C2 command-mode agent usable" login "$S2" "$T/pub/ed25519.pub"
START=$(date +%s)
kill -9 "$APP"; wait "$APP" 2>/dev/null || true
for _ in $(seq 150); do kill -0 "$C2" 2>/dev/null || break; sleep 0.1; done
ELAPSED=$(($(date +%s) - START))
check "C2 agent exits after app SIGKILL (${ELAPSED}s)" bash -c "! kill -0 $C2 2>/dev/null"
check "C2 socket removed" test ! -e "$S2"

# --- D: no key material on disk ------------------------------------------------
echo "== D: disk check (fs_usage needs sudo; using find -newer + grep + lsof above)"
ls -la "$T" "$T/ag" >"$T/after.txt"
NEW="$(find /tmp/ "${TMPDIR:-/tmp}" "$T" "$HERE" -newer "$MARK" -type f 2>/dev/null | grep -v '/.build/' || true)"
echo "      files created/modified since marker: $(printf '%s\n' "$NEW" | grep -c . || true)"
leak=0
while IFS= read -r f; do
    [ -n "$f" ] || continue
    if grep -qs 'PRIVATE KEY' "$f"; then echo "      LEAK marker in $f"; leak=1; fi
    for l in "${LEAK[@]}"; do grep -qsF -- "$l" "$f" && { echo "      LEAK body in $f"; leak=1; }; done
done <<<"$NEW"
check "D no new/modified file contains private key material" test "$leak" -eq 0
check "D no '(stdin)-cert.pub' or key files in agent dir" bash -c "[ -z \"\$(ls -A '$T/ag')\" ]"

echo
if [ "$FAILS" -eq 0 ]; then echo "S2: ALL PASS"; exit 0; else echo "S2: $FAILS FAILURE(S)"; exit 1; fi
