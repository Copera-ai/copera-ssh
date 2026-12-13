#!/bin/bash
# S7: legacy server (sshd-legacy on 127.0.0.1:2223 offers only ssh-rsa, dh-group14-sha1,
# aes128-cbc, hmac-sha1). Which -o options connect, and how the failure reads in the log.
source "$(dirname "$0")/../common.sh"
build_askpass || { echo "build failed"; exit 1; }
new_tmp; trap cleanup EXIT
ssh_base 2223 "$T/kh"
PW=$'*\tcontinue connecting\tyes\n*\tpassword: $\ttermio-dev-pw\n'
NOPK=(-o PubkeyAuthentication=no)
for q in kex key cipher mac; do echo "      ssh -Q $q has legacy: $(ssh -Q $q | grep -xE 'diffie-hellman-group14-sha1|ssh-rsa|aes128-cbc|hmac-sha1' | tr '\n' ' ')"; done

negot() { # expected failure kind, extra opts...
  local kind="$1"; shift
  rm -f "$T/l"  # -E appends
  run_host "$PW" "$@" "${SSHO[@]}" "${NOPK[@]}" -v -E "$T/l" pw@127.0.0.1 true
  local line; line=$(grep -E '^Unable to negotiate' "$T/l")
  check "fails on '$kind' -> 255: ${line#Unable to negotiate with }" test "$RC" = 255 && grep -q "no matching $kind found" "$T/l"
}
negot "key exchange method"
negot "host key type" -o KexAlgorithms=+diffie-hellman-group14-sha1
negot "cipher" -o KexAlgorithms=+diffie-hellman-group14-sha1 -o HostKeyAlgorithms=+ssh-rsa

LEGACY=(-o KexAlgorithms=+diffie-hellman-group14-sha1 -o HostKeyAlgorithms=+ssh-rsa
        -o PubkeyAcceptedAlgorithms=+ssh-rsa -o Ciphers=+aes128-cbc -o MACs=+hmac-sha1)
rm -f "$T/l"; run_host "$PW" "${LEGACY[@]}" "${SSHO[@]}" "${NOPK[@]}" -v -E "$T/l" pw@127.0.0.1 true
check "password login with the 5 legacy options" test "$RC" = 0
grep -E 'kex: (algorithm|host key algorithm|server->client cipher)' "$T/l" | sed 's/^debug1: /      /'

ssh-keygen -q -t rsa -b 3072 -N '' -C s7 -f "$T/rsa"
docker exec -i termio-dev-sshd-legacy-1 authorize key < "$T/rsa.pub"
KEYO=(-o IdentitiesOnly=yes -o IdentityFile="$T/rsa")
rm -f "$T/l"; run_host "" "${KEYO[@]}" -o KexAlgorithms=+diffie-hellman-group14-sha1 -o HostKeyAlgorithms=+ssh-rsa \
  -o Ciphers=+aes128-cbc "${SSHO[@]}" -v -E "$T/l" key@127.0.0.1 true
check "RSA key without PubkeyAcceptedAlgorithms=+ssh-rsa -> 'no mutual signature algorithm', denied" \
  test "$RC" = 255 && grep -q 'no mutual signature algorithm' "$T/l"
rm -f "$T/l"; run_host "" "${KEYO[@]}" "${LEGACY[@]}" "${SSHO[@]}" -v -E "$T/l" key@127.0.0.1 true
check "RSA key with PubkeyAcceptedAlgorithms=+ssh-rsa -> OK (ssh-rsa SHA-1 signature)" test "$RC" = 0
docker exec termio-dev-sshd-legacy-1 authorize key --clear

# The modern server still works with the legacy options on (they only append, '+').
ssh_base 2222 "$T/kh2"
rm -f "$T/l"; run_host "$PW" "${LEGACY[@]}" "${SSHO[@]}" "${NOPK[@]}" -v -E "$T/l" pw@127.0.0.1 true
check "legacy options are harmless on a modern server (still negotiates modern algorithms)" \
  test "$RC" = 0 && grep -q 'kex: algorithm: mlkem768x25519-sha256' "$T/l"
finish
