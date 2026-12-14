#!/bin/sh
# Reproduce a guest kernel panic in the QEMU challenge (the outcome of a successful / failed
# kernel exploit). Uses the container-internal fault-injection serial (ttyS1 -> unix socket);
# it is not published anywhere. The guest panics, QEMU exits (-no-reboot), the container dies.
set -eu
C="${1:-toss-kernel-1}"
echo "[chaos] triggering guest kernel panic in $C"
docker exec "$C" sh -c 'echo "echo c > /proc/sysrq-trigger" | socat -t2 - UNIX-CONNECT:/run/vm/ctl.sock'
