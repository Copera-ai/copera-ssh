#!/usr/bin/env bash
# Spike S6: SFTP over a ControlMaster mux. Builds the Swift SFTP v3 client, then against the dev sshd
# (127.0.0.1:2222, user pw) checks: ControlPath length limits, no second auth prompt, every SFTP op +
# 64 MiB round trip, master-death behaviour, standalone master creation. Exit 0 = all PASS.
# S6_BENCH=1 adds the 1 GiB throughput benchmark (ours at several windows vs sftp vs scp).
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
cd "$HERE"

HOST=pw@127.0.0.1
unset SSH_AUTH_SOCK
export SSH_ASKPASS="$HERE/askpass.sh" SSH_ASKPASS_REQUIRE=force
export S6_PASSWORD=termio-dev-pw # dev-only credential of deploy/dev-sshd
WORK=$(mktemp -d "${TMPDIR:-/tmp}/s6.XXXXXX")
export S6_ASKPASS_LOG="$WORK/askpass.log"
: >"$S6_ASKPASS_LOG"

# ControlPath option A (recommended): per-user private $TMPDIR (/var/folders/.../T/, 0700, 49 chars)
# + an app-computed 16-hex hash instead of %C (40 hex), which does not fit there.
HASH16=$(printf '%s' "$HOST:2222" | shasum -a 256 | cut -c1-16)
CTLDIR_A="${TMPDIR%/}/tm$$"
CTL_A="$CTLDIR_A/$HASH16"
# ControlPath option B: short shared dir /tmp/termio-<uid>/ (must verify owner+0700, not a symlink) + %C.
CTLDIR_B="/tmp/termio-s6-$(id -u)-$$"
CTL_B="$CTLDIR_B/%C"
mkdir -m 700 "$CTLDIR_A" "$CTLDIR_B"

SSHO=(-F none -o Port=2222 -o "UserKnownHostsFile=$WORK/known_hosts" -o StrictHostKeyChecking=accept-new
  -o IdentityAgent=none -o IdentityFile=none -o PubkeyAuthentication=no -o PreferredAuthentications=password
  -o NumberOfPasswordPrompts=1 -o LogLevel=ERROR)
BIN="$HERE/.build/release/S6SFTP"
FAILS=0
BGPIDS=()
pass() { echo "PASS $*"; }
fail() {
  echo "FAIL $*"
  FAILS=$((FAILS + 1))
}
prompts() { wc -l <"$S6_ASKPASS_LOG" | tr -d ' '; }
now() { perl -MTime::HiRes=time -e 'printf "%.3f\n", time'; }
ctl() { ssh "${SSHO[@]}" -o "ControlPath=$1" -O "$2" "$HOST" 2>&1; }
sftp_via() { "$BIN" "$@" -- "${SSHO[@]}" -o ControlMaster=no -o "ControlPath=$CTL" -s "$HOST" sftp; }

cleanup() {
  set +e
  for c in "$CTL_A" "$CTL_B"; do ctl "$c" exit >/dev/null 2>&1; done
  for p in "${BGPIDS[@]+"${BGPIDS[@]}"}"; do kill "$p" 2>/dev/null; done
  rm -rf "${WORK:?}"
  rm -f "${CTLDIR_A:?}"/* "${CTLDIR_B:?}"/* 2>/dev/null
  rmdir "$CTLDIR_A" "$CTLDIR_B" 2>/dev/null
}
trap cleanup EXIT

# "Terminal tab": ssh running a command, ControlMaster=auto. $1 = ControlPersist value. Sets MASTER_FG.
start_master() {
  ssh "${SSHO[@]}" -o ControlMaster=auto -o "ControlPersist=$1" -o "ControlPath=$CTL" "$HOST" sleep 600 \
    </dev/null >>"$WORK/master.log" 2>&1 &
  MASTER_FG=$!
  BGPIDS+=("$MASTER_FG")
  for _ in $(seq 50); do
    ctl "$CTL" check >/dev/null 2>&1 && return 0
    sleep 0.1
  done
  echo "master did not come up"
  return 1
}

echo "== build"
swift build -c release 2>&1 | grep -E 'warning:|error:|Compiling|Build complete' || true
[[ -x "$BIN" ]] || { echo "build failed"; exit 1; }

echo "== 1. ControlPath"
LONG="${TMPDIR%/}/termio-s6-$$"
mkdir -m 700 "$LONG"
before=$(prompts)
out=$(ssh "${SSHO[@]}" -o ControlMaster=yes -o "ControlPath=$LONG/%C" -n "$HOST" true 2>&1) && rc=0 || rc=$?
rmdir "$LONG"
if [[ $rc == 255 && $out == *"too long for Unix domain socket"* ]]; then
  pass "\$TMPDIR/termio/%C rejected AFTER auth (prompts +$(($(prompts) - before))): ${out%%:*}"
else fail "expected too-long ControlPath error, got rc=$rc $out"; fi
echo "  option A: $CTL_A (${#CTL_A} chars; ssh appends 17 during bind, limit 104 incl NUL)"

CTL=$CTL_A
before=$(prompts)
start_master 120
p1=$(prompts)
echo "  $(ctl "$CTL" check)"
[[ $((p1 - before)) == 1 ]] && pass "master up, 1 askpass prompt" || fail "master prompts=$((p1 - before))"

echo "== 2. functional (all ops + 64 MiB round trip) via mux, ControlMaster=no"
sftp_via functional "$WORK" | tee "$WORK/func.log" || fail "functional"
[[ $(prompts) == "$p1" ]] && pass "SFTP over mux: no second auth prompt" || fail "SFTP prompted again"
sha=$(awk '/^SHA /{print $2}' "$WORK/func.log")
rf=$(awk '/^REMOTE_FILE /{print $2}' "$WORK/func.log")
rd=$(awk '/^REMOTE_DIR /{print $2}' "$WORK/func.log")
rsha=$(ssh "${SSHO[@]}" -o "ControlPath=$CTL" "$HOST" sha256sum "$rf" | cut -d' ' -f1)
[[ -n $sha && $sha == "$rsha" ]] && pass "remote sha256sum matches" || fail "remote sha $rsha != $sha"
sftp_via cleanup "$rf" "$rd" >/dev/null && pass "cleanup via REMOVE/RMDIR" || fail "cleanup"

echo "== 4. master dies during a download (256 MiB, hook fires after 16 MiB)"
KF="s6-kill-$$.bin"
ssh "${SSHO[@]}" -o "ControlPath=$CTL" "$HOST" "head -c 268435456 /dev/urandom > $KF"
run_kill() { # $1 label, $2 hook command, $3 expect: ok|err
  local log="$WORK/kill-$1.log"
  sftp_via download "$KF" "$WORK/kill.bin" 64 32768 16777216 "$2" >"$log" 2>&1 || true
  rm -f "$WORK/kill.bin"
  local res
  res=$(grep -E '^(RESULT|ERROR)' "$log" | head -1)
  echo "  [$1] $(grep '^HOOK' "$log" | cut -c1-60)... -> $res"
  if [[ $3 == ok && $res == RESULT*bytes=268435456* ]] || [[ $3 == err && $res == ERROR* ]]; then
    pass "$1 ($3)"
  else fail "$1 expected $3"; fi
}
run_kill kill-foreground-tab "kill $MASTER_FG" ok
# A stopped master stops listening (so `-O exit` can no longer reach it) but lives on while any
# session is open: remember its pid and kill it explicitly.
STOPPED_PID=$(ctl "$CTL" check | sed -E 's/.*pid=([0-9]+).*/\1/')
BGPIDS+=("$STOPPED_PID")
run_kill ssh-O-stop "ssh ${SSHO[*]} -o ControlPath=$CTL -O stop $HOST" ok
ctl "$CTL" check >/dev/null 2>&1 && echo "  after -O stop: master still running" || echo "  after -O stop: master gone"
kill "$STOPPED_PID" 2>/dev/null || true
ctl "$CTL" exit >/dev/null 2>&1 || true
start_master 120
run_kill ssh-O-exit "ssh ${SSHO[*]} -o ControlPath=$CTL -O exit $HOST" err
start_master 120
MPID=$(ctl "$CTL" check | sed -E 's/.*pid=([0-9]+).*/\1/')
run_kill sigterm-background-master "kill $MPID" err
start_master no
run_kill no-persist-kill-foreground "kill $MASTER_FG" err
ctl "$CTL" exit >/dev/null 2>&1 || true
start_master 120
ssh "${SSHO[@]}" -o "ControlPath=$CTL" "$HOST" rm -f "$KF"

echo "== 5. standalone: SFTP creates the master (option B: $CTL_B), terminal reuses it"
CTL=$CTL_B
before=$(prompts)
"$BIN" probe -- "${SSHO[@]}" -o ControlMaster=auto -o ControlPersist=60 -o "ControlPath=$CTL" -s "$HOST" sftp | sed 's/^/  /'
p1=$(prompts)
echo "  $(ctl "$CTL" check)"
[[ $((p1 - before)) == 1 ]] && pass "standalone SFTP: 1 askpass prompt, master persisted" || fail "standalone prompts=$((p1 - before))"
out=$(ssh "${SSHO[@]}" -o ControlMaster=auto -o "ControlPath=$CTL" "$HOST" echo term-ok </dev/null)
[[ $out == term-ok && $(prompts) == "$p1" ]] && pass "terminal session reused SFTP's master (no prompt)" || fail "terminal reuse"

if [[ ${S6_BENCH:-0} == 1 ]]; then
  CTL=$CTL_A
  echo "== 3. benchmark 1 GiB"
  SIZE=1073741824
  lfree=$(df -k "$WORK" | awk 'NR==2{print $4}')
  rfree=$(ssh "${SSHO[@]}" -o "ControlPath=$CTL" "$HOST" "df -k ~ | awk 'NR==2{print \$4}'")
  ((lfree > 4 * 1048576 && rfree > 2 * 1048576)) || { fail "not enough disk (local ${lfree}k remote ${rfree}k)"; exit 1; }
  head -c $SIZE /dev/urandom >"$WORK/src.bin"
  SRCSHA=$(openssl dgst -sha256 -r "$WORK/src.bin" | cut -d' ' -f1)
  RB="s6-bench-$$.bin"
  ROWS=()
  rsha() { ssh "${SSHO[@]}" -o "ControlPath=$CTL" "$HOST" sha256sum "$RB" | cut -d' ' -f1; }
  lsha() { openssl dgst -sha256 -r "$WORK/dl.bin" | cut -d' ' -f1; }
  mb() { perl -e "printf '%.0f', $SIZE/1048576/($2-$1)"; }
  verify() { # $1 label $2 up|down
    local s
    if [[ $2 == up ]]; then s=$(rsha); else s=$(lsha); fi
    [[ $s == "$SRCSHA" ]] && echo ok || { fail "$1 $2 sha mismatch"; echo BAD; }
  }
  for wc in "1 32768" "8 32768" "16 32768" "64 32768" "128 32768" "16 261120" "64 261120"; do
    read -r w c <<<"$wc"
    t0=$(now); sftp_via upload "$WORK/src.bin" "$RB" "$w" "$c" >/dev/null; t1=$(now)
    up=$(mb "$t0" "$t1"); vu=$(verify "ours $wc" up)
    t0=$(now); sftp_via download "$RB" "$WORK/dl.bin" "$w" "$c" >/dev/null; t1=$(now)
    down=$(mb "$t0" "$t1"); vd=$(verify "ours $wc" down)
    rm -f "$WORK/dl.bin"
    ROWS+=("ours window=$w chunk=$c|$up|$down|$vu/$vd")
    echo "  ${ROWS[${#ROWS[@]}-1]}"
  done
  printf 'put %s %s\n' "$WORK/src.bin" "$RB" >"$WORK/put.batch"
  printf 'get %s %s\n' "$RB" "$WORK/dl.bin" >"$WORK/get.batch"
  SFTPB=(sftp -q "${SSHO[@]}" -o ControlMaster=no -o "ControlPath=$CTL")
  t0=$(now); "${SFTPB[@]}" -b "$WORK/put.batch" "$HOST" >/dev/null; t1=$(now)
  up=$(mb "$t0" "$t1"); vu=$(verify sftp up)
  t0=$(now); "${SFTPB[@]}" -b "$WORK/get.batch" "$HOST" >/dev/null; t1=$(now)
  down=$(mb "$t0" "$t1"); vd=$(verify sftp down); rm -f "$WORK/dl.bin"
  ROWS+=("/usr/bin/sftp (64x32K default)|$up|$down|$vu/$vd")
  for mode in "" "-O"; do
    SCPB=(scp -q $mode "${SSHO[@]}" -o ControlMaster=no -o "ControlPath=$CTL")
    t0=$(now); "${SCPB[@]}" "$WORK/src.bin" "$HOST:$RB"; t1=$(now)
    up=$(mb "$t0" "$t1"); vu=$(verify "scp$mode" up)
    t0=$(now); "${SCPB[@]}" "$HOST:$RB" "$WORK/dl.bin"; t1=$(now)
    down=$(mb "$t0" "$t1"); vd=$(verify "scp$mode" down); rm -f "$WORK/dl.bin"
    ROWS+=("/usr/bin/scp ${mode:-(sftp mode)}|$up|$down|$vu/$vd")
  done
  ssh "${SSHO[@]}" -o "ControlPath=$CTL" "$HOST" rm -f "$RB"
  rm -f "$WORK/src.bin"
  echo
  printf '| %-34s | %8s | %8s | %-7s |\n' client "up MB/s" "down MB/s" sha256
  for r in "${ROWS[@]}"; do IFS='|' read -r a b c d <<<"$r"; printf '| %-34s | %8s | %8s | %-7s |\n' "$a" "$b" "$c" "$d"; done
fi

echo "== askpass log ($(prompts) prompts total)"
sed 's/^/  /' "$S6_ASKPASS_LOG"
if [[ $FAILS == 0 ]]; then echo "ALL PASS"; else echo "$FAILS FAILURE(S)"; exit 1; fi
