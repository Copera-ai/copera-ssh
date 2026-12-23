#!/bin/sh
# usage: stop.sh <work dir>. Stops what start.sh started. The directory stays.
for name in sshd.main fake; do
  if [ -f "$1/$name.pid" ]; then kill "$(cat "$1/$name.pid")" 2>/dev/null || true; fi
done
