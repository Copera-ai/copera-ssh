#!/usr/bin/env bash
# Signs one Windows file from macOS with Azure Artifact Signing. pack.sh calls it for every program file.
# Usage: windows/scripts/sign.sh <file>
#
# A file that already carries a signature (.NET, Windows App SDK, WebView2) is left as it is.
# Env, set by pack.sh: AZURE_SIGN_ENDPOINT, AZURE_SIGN_PROFILE (account/profile), AZURE_SIGN_TOKEN (never an argument).
set -euo pipefail

file="$1"
# osslsigncode also fails on good signatures, because Microsoft's root certificate is not on a Mac: read what it says.
found="$(osslsigncode verify -in "$file" 2>&1 || true)"
case "$found" in
  *"Signature Index: 0"*) exit 0 ;;
  *"No signature found"*) ;;
  *) echo "error: cannot tell whether $file is signed" >&2; exit 1 ;;
esac
# The certificate lasts three days; the timestamp keeps the signature valid afterwards.
jsign --storetype TRUSTEDSIGNING --keystore "$AZURE_SIGN_ENDPOINT" --storepass env:AZURE_SIGN_TOKEN \
  --alias "$AZURE_SIGN_PROFILE" --alg SHA-256 --tsaurl http://timestamp.acs.microsoft.com --tsmode RFC3161 "$file"
