#!/bin/sh
# Logging askpass for the spike: one line per invocation, so tests can count auth prompts.
# Dev-only password comes from S6_PASSWORD (deploy/dev-sshd test server).
printf '%s pid=%s ppid=%s prompt=%s\n' "$(date +%H:%M:%S)" "$$" "$PPID" "$1" >> "${S6_ASKPASS_LOG:?}"
case "$1" in
  *assword*) printf '%s\n' "${S6_PASSWORD:?}" ;;
  *) exit 1 ;; # never confirm anything else (host keys use accept-new)
esac
