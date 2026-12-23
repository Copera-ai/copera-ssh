#!/bin/sh
# usage: start.sh <empty work dir> [python with asyncssh]. Starts an unprivileged OpenSSH sshd (8122, and 8123 without the
# posix-rename extension) and the fake servers. Without Python the tests start their own fake servers.
set -eu
D=$1; PY=${2:-}; HERE=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$D/remote"; chmod 700 "$D"
gen() { ssh-keygen -q -C test "$@"; }
gen -t ed25519 -N '' -f "$D/ed25519"; gen -t rsa -b 3072 -N '' -f "$D/rsa"
for b in 256 384 521; do gen -t ecdsa -b $b -N '' -f "$D/ecdsa$b"; done
gen -t ed25519 -N 'test pass' -f "$D/ed25519_enc"; gen -t rsa -N 'test pass' -f "$D/rsa_enc"
gen -t ed25519 -N '' -f "$D/host"
cat "$D"/*.pub > "$D/authorized_keys"
ssh-keygen -lf "$D/host.pub" > "$D/host.fingerprint"
echo "$D/remote" > "$D/sftpdir"
cat > "$D/sshd_config" <<EOF
Port 8122
Port 8123
ListenAddress 127.0.0.1
HostKey $D/host
AuthorizedKeysFile $D/authorized_keys
PidFile $D/sshd.pid
UsePAM no
StrictModes no
PasswordAuthentication no
KbdInteractiveAuthentication no
Subsystem sftp internal-sftp
EOF
# The tests leave at the host key, drop connections and kill servers all the time, which OpenSSH 9.8 and later punishes.
if /usr/sbin/sshd -t -f "$D/sshd_config" -o PerSourcePenalties=no 2>/dev/null; then
  echo 'PerSourcePenalties no' >> "$D/sshd_config"
fi
printf 'Match LocalPort 8123\n  ForceCommand internal-sftp -P posix-rename\n' >> "$D/sshd_config"
nohup /usr/sbin/sshd -D -f "$D/sshd_config" -E "$D/sshd.log" >/dev/null 2>&1 &
echo $! > "$D/sshd.main.pid"
if [ -n "$PY" ]; then
  nohup "$PY" "$HERE/test_servers.py" "$D" 8122 > "$D/fake.log" 2>&1 &
  echo $! > "$D/fake.pid"
fi
sleep 3
kill -0 "$(cat "$D/sshd.main.pid")" || { cat "$D/sshd.log"; exit 1; }
[ -z "$PY" ] || cat "$D/fake.log"
