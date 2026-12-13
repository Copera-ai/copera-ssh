#!/usr/bin/env bash
# OWNER ONLY, run once in your own Terminal (`make sparkle-key`): creates the Sparkle EdDSA key
# in the login keychain under account "termio" (or reuses it), writes the PUBLIC key to the
# gitignored .sparkle-public-key (read by `make build` and scripts/release.sh as SUPublicEDKey)
# and exports the private key backup to ~/Desktop/termio-sparkle.key (chmod 600) for the vault.
# The private key is never printed. Losing it means installed copies can never update again.
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck source=scripts/lib.sh
source scripts/lib.sh

BIN="$(scripts/sparkle-tools.sh)"
BACKUP="$HOME/Desktop/$SPARKLE_ACCOUNT-sparkle.key"

# Creates the key only when the account has none (generate_keys refuses to overwrite).
"$BIN/generate_keys" --account "$SPARKLE_ACCOUNT" >/dev/null 2>&1 || true
PUB="$("$BIN/generate_keys" --account "$SPARKLE_ACCOUNT" -p)"
is_public_key "$PUB" || die "generate_keys did not return a public key for account '$SPARKLE_ACCOUNT'"
printf '%s\n' "$PUB" >.sparkle-public-key
echo "public key written to apps/macos/.sparkle-public-key"

if [[ -e "$BACKUP" ]]; then
  echo "backup already exists: $BACKUP (left untouched)"
else
  "$BIN/generate_keys" --account "$SPARKLE_ACCOUNT" -x "$BACKUP"
  chmod 600 "$BACKUP"
  echo "private key exported to $BACKUP: store it in the vault, then delete the Desktop copy"
fi
