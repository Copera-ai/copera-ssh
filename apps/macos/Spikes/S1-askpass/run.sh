#!/bin/bash
# S1: askpass round trip over a Unix socket (password, passphrase, keyboard-interactive,
# host-key confirm, wrong answer, cancel). Exits 0 when every check passes.
source "$(dirname "$0")/../common.sh"
build_askpass || { echo "build failed"; exit 1; }
new_tmp; trap 'cleanup; [ -n "${AG:-}" ] && kill "$AG" 2>/dev/null' EXIT
ssh_base 2222 "$T/kh"
NOPK=(-o PubkeyAuthentication=no)
YES=$'1\tcontinue connecting\tyes\n'
PW=$'*\tpw@127.0.0.1\'s password: $\ttermio-dev-pw\n'
TOTP=$'*\tVerification code: $\t!totp:JBSWY3DPEHPK3PXP\n'

run_host "$YES$PW" "${SSHO[@]}" "${NOPK[@]}" pw@127.0.0.1 'echo OK'
check "password + unknown host key confirm" test "$RC" = 0 -a "$(cat "$T/out")" = OK -a "$(prompts)" = 2
check "host-key prompt has no SSH_ASKPASS_PROMPT hint" grep -q '"hint":"","kind":"prompt".*continue connecting' "$T/log"

run_host "$PW" "${SSHO[@]}" "${NOPK[@]}" pw@127.0.0.1 'echo OK'
check "known host: password only" test "$RC" = 0 -a "$(prompts)" = 1

run_host $'1\tpassword\twrong\n'"$PW" "${SSHO[@]}" "${NOPK[@]}" pw@127.0.0.1 'echo OK'
check "wrong password -> same prompt again, then OK" test "$RC" = 0 -a "$(prompts)" = 2
check "wrong password -> stderr 'Permission denied, please try again.'" grep -q 'please try again' "$T/err"

run_host $'*\tpassword\t!cancel\n' "${SSHO[@]}" "${NOPK[@]}" pw@127.0.0.1 'echo OK'
check "cancel does not abort: ssh re-asks NumberOfPasswordPrompts(3) times, exit 255" \
  test "$RC" = 255 -a "$(prompts)" = 3

run_host $'*\tpassword\t!cancel\n' "${SSHO[@]}" "${NOPK[@]}" -o NumberOfPasswordPrompts=1 pw@127.0.0.1 'echo OK'
check "cancel with NumberOfPasswordPrompts=1 -> one prompt, exit 255" test "$RC" = 255 -a "$(prompts)" = 1

run_host $'*\t^-\\|\\(kbd@127.0.0.1\\) Password: $\ttermio-dev-pw\n'"$TOTP" "${SSHO[@]}" "${NOPK[@]}" kbd@127.0.0.1 'echo OK'
check "keyboard-interactive: two separate prompts" test "$RC" = 0 -a "$(prompts)" = 2

ssh-keygen -q -t ed25519 -N 'fixture-pass' -C s1 -f "$T/k"
docker exec -i termio-dev-sshd-1 authorize key < "$T/k.pub"
run_host $'1\tEnter passphrase for key\twrong\n*\tEnter passphrase for key \'.*\': $\tfixture-pass\n' \
  "${SSHO[@]}" -o IdentitiesOnly=yes -i "$T/k" key@127.0.0.1 'echo OK'
check "key passphrase (wrong once, then right)" test "$RC" = 0 -a "$(prompts)" = 2

run_host $'*\tEnter passphrase\t!cancel\n' "${SSHO[@]}" -o IdentitiesOnly=yes -i "$T/k" key@127.0.0.1 'echo OK'
check "passphrase cancel skips the key -> Permission denied (publickey)" \
  test "$RC" = 255 -a "$(prompts)" = 1 && grep -q 'Permission denied (publickey)' "$T/err"

rm -f "$T/kh"
run_host $'*\tcontinue connecting\tno\n' "${SSHO[@]}" "${NOPK[@]}" pw@127.0.0.1 true
check "host key rejected -> 'Host key verification failed.' exit 255" \
  test "$RC" = 255 && grep -q 'Host key verification failed' "$T/err"

FP=$(ssh-keyscan -p 2222 -t ed25519 127.0.0.1 2>/dev/null | ssh-keygen -lf - | awk '{print $2}')
printf -v FPRULE '1\tcontinue connecting\t%s\n' "$FP"
run_host "$FPRULE$PW" "${SSHO[@]}" "${NOPK[@]}" pw@127.0.0.1 true
check "host key accepted by answering its fingerprint" test "$RC" = 0 -a -s "$T/kh"

# Agent-side confirmation (ssh-add -c) is the one place SSH_ASKPASS_PROMPT=confirm shows up.
cat > "$T/ap" <<EOF
#!/bin/sh
printf '%s|%s\n' "\${SSH_ASKPASS_PROMPT-unset}" "\$1" >> "$T/agentlog"
EOF
chmod +x "$T/ap"
env -i PATH=/usr/bin:/bin DISPLAY=:0 SSH_ASKPASS="$T/ap" SSH_ASKPASS_REQUIRE=force ssh-agent -D -a "$T/a" >/dev/null 2>&1 &
AG=$!; sleep 0.5
ssh-keygen -q -t ed25519 -N '' -C s1c -f "$T/c"; docker exec -i termio-dev-sshd-1 authorize key < "$T/c.pub"
SSH_AUTH_SOCK="$T/a" ssh-add -q -c "$T/c"; rm -f "$T/c"
# ssh keeps the FIRST value of an option, so IdentityAgent must precede ssh_base's "none".
run_host "$PW" -o IdentityAgent="$T/a" "${SSHO[@]}" -o IdentitiesOnly=yes -o IdentityFile="$T/c.pub" key@127.0.0.1 true
check "ssh-add -c: agent runs askpass with SSH_ASKPASS_PROMPT=confirm" \
  test "$RC" = 0 && grep -q '^confirm|Allow use of key s1c?' "$T/agentlog"
kill "$AG"; AG=
finish
