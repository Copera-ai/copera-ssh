#!/bin/bash
# S3: our own known-hosts store rendered into a per-session temp UserKnownHostsFile.
# Uses a throwaway sshd on 127.0.0.1:2224 (same image) so host-key rotation affects nobody else.
source "$(dirname "$0")/../common.sh"
build_askpass || { echo "build failed"; exit 1; }
new_tmp
C=termio-s3-sshd
trap 'cleanup; docker rm -f $C >/dev/null 2>&1' EXIT
docker rm -f $C >/dev/null 2>&1
docker run -d --rm --name $C -p 127.0.0.1:2224:22 termio-dev-sshd:local >/dev/null
for _ in $(seq 50); do ssh-keyscan -p 2224 127.0.0.1 >/dev/null 2>&1 && break; sleep 0.2; done
STORE="$T/store"      # stands in for the app's database: plain known_hosts lines
KH="$T/session_kh"     # what one ssh session sees
ssh_base 2224 "$KH"
NOPK=(-o PubkeyAuthentication=no -o HashKnownHosts=no)
PW=$'*\tpassword: $\ttermio-dev-pw\n'

# 1. unknown key -> prompt -> "Add and continue": ssh appends a line, the app persists it.
: > "$KH"
run_host $'1\tcontinue connecting\tyes\n'"$PW" "${SSHO[@]}" "${NOPK[@]}" pw@127.0.0.1 true
check "unknown key: prompt through askpass, accept -> exit 0" test "$RC" = 0 -a "$(prompts)" = 2
check "ssh appended exactly one plain '[host]:port type key' line" \
  test "$(wc -l < "$KH" | tr -d ' ')" = 1 -a "$(cut -d' ' -f1 "$KH")" = "[127.0.0.1]:2224"
check "stderr says 'Permanently added'" grep -q "Permanently added '\[127.0.0.1\]:2224'" "$T/err"
cp "$KH" "$STORE"

# 2. "Continue without saving": accept, then the app simply discards the temp file.
: > "$KH"
run_host $'1\tcontinue connecting\tyes\n'"$PW" "${SSHO[@]}" "${NOPK[@]}" pw@127.0.0.1 true
: > "$KH"
run_host $'1\tcontinue connecting\tyes\n'"$PW" "${SSHO[@]}" "${NOPK[@]}" pw@127.0.0.1 true
check "continue without saving: next session asks again" test "$RC" = 0 -a "$(prompts)" = 2

# 3. known key rendered from the store -> no host-key prompt.
cp "$STORE" "$KH"
run_host "$PW" "${SSHO[@]}" "${NOPK[@]}" pw@127.0.0.1 true
check "known key: no host-key prompt" test "$RC" = 0 -a "$(prompts)" = 1

# 3b. hashed entry also matches (ssh-keygen -H); a bare host entry is accepted as a fallback for any port.
cp "$STORE" "$KH"; ssh-keygen -q -H -f "$KH" >/dev/null 2>&1; rm -f "$KH.old"
run_host "$PW" "${SSHO[@]}" "${NOPK[@]}" pw@127.0.0.1 true
check "hashed |1| entry matches" test "$RC" = 0 -a "$(prompts)" = 1 && grep -q '^|1|' "$KH"
sed 's/^\[127.0.0.1\]:2224 /127.0.0.1 /' "$STORE" > "$KH"
run_host $'*\tcontinue connecting\tno\n'"$PW" "${SSHO[@]}" "${NOPK[@]}" -v pw@127.0.0.1 true
check "bare 'host' entry ALSO matches port 2224 ('found matching key w/out port'), no prompt" \
  test "$RC" = 0 -a "$(prompts)" = 1 && grep -q 'found matching key w/out port' "$T/err"

# 4. KnownHostsCommand alternative: the store is served on stdout, nothing rendered to disk.
: > "$KH"
cat > "$T/khcmd" <<EOF
#!/bin/sh
echo "\$*" >> "$T/khcmd.log"
cat "$STORE"
EOF
chmod +x "$T/khcmd"
run_host "$PW" "${SSHO[@]}" "${NOPK[@]}" -o KnownHostsCommand="$T/khcmd %H %p %t %f" pw@127.0.0.1 true
check "KnownHostsCommand: known key, no prompt, temp file stays empty" \
  test "$RC" = 0 -a "$(prompts)" = 1 -a ! -s "$KH"
sed "s/SHA256:[^ ]*/<fp>/; s/^/      KnownHostsCommand called with: /" "$T/khcmd.log"

# 5. changed key: rotate the server's host keys, connect with the stored (old) line.
OLDFP=$(ssh-keygen -lf "$STORE" | awk '{print $2}')
docker exec $C rotate-hostkeys
sleep 0.5
cp "$STORE" "$KH"
run_host $'*\tcontinue connecting\tyes\n'"$PW" "${SSHO[@]}" "${NOPK[@]}" pw@127.0.0.1 true
NEWFP=$(sed -n 's/.*key sent by the remote host is$//; /^SHA256:/p' "$T/err" | head -1)
check "changed key: exit 255, no prompt at all, auth never attempted" test "$RC" = 255 -a "$(prompts)" = 0
check "changed key: stderr banner + new fingerprint + 'Offending ... key in <file>:1'" \
  grep -q 'REMOTE HOST IDENTIFICATION HAS CHANGED' "$T/err" -a
grep -q "Offending ED25519 key in $KH:1" "$T/err" && grep -q 'Host key verification failed.' "$T/err" \
  && echo "PASS  offending line + 'Host key verification failed.'" || { echo "FAIL  offending line"; FAIL=$((FAIL+1)); }
check "fingerprints differ (old from store, new from stderr)" test -n "$NEWFP" -a "$NEWFP" != "$OLDFP"
cp "$T/err" "$T/changed.txt"
sed 's/SHA256:[A-Za-z0-9+\/]*/SHA256:<fp>/g' "$T/changed.txt" > "$(dirname "$0")/changed-key-stderr.txt"
finish
