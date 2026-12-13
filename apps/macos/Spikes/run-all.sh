#!/bin/bash
# Runs every Phase 1 spike in order against the dev sshd and prints one verdict line each.
# Needs: docker compose -f deploy/compose.dev.yml up -d --build sshd sshd-legacy
# S4 briefly shows a window (no synthetic input). S6_BENCH=1 adds the 1 GB benchmark.
cd "$(dirname "$0")" || exit 1
rc=0
for s in S1-askpass S2-agent S3-known-hosts S4-swiftterm S5-stages S6-sftp S7-legacy; do
  start=$(date +%s)
  if ./$s/run.sh > "/tmp/spike-$s.log" 2>&1; then v=PASS; else v=FAIL; rc=1; fi
  printf '%-16s %s  (%ss, log /tmp/spike-%s.log)\n' "$s" "$v" "$(( $(date +%s) - start ))" "$s"
done
exit $rc
