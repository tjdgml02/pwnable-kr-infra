#!/bin/sh
# Reproduce the OOM incident: stream 600 MB with no newline into pyecho (mem_limit 256m).
# PID 1 buffers it -> cgroup OOM killer -> container exits with OOMKilled=true -> healer restarts.
set -eu
PORT="${1:-10002}"
echo "[chaos] streaming 600MB w/o newline to 127.0.0.1:$PORT"
head -c 600000000 /dev/zero | nc -w 5 127.0.0.1 "$PORT" >/dev/null 2>&1 || true
