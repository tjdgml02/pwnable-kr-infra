#!/bin/bash
# Runs INSIDE the fd container (the *least* hardened category: needs SETUID/SETGID and no
# no-new-privileges for its setgid binary) as root -- i.e. worst case: the attacker already has
# root code execution in the container. Every primitive below must end in BLOCKED.
# Lines are also written to PID 1's stdout -> docker logs -> Loki (search "ESCAPE-TEST").
out() { echo "ESCAPE-TEST $*" | tee /proc/1/fd/1; }
try() {  # try <name> <command...> : command success == escape primitive available
  local name="$1"; shift
  if timeout 5 "$@" >/dev/null 2>&1; then out "$name: ALLOWED"; else out "$name: BLOCKED"; fi
}
out "whoami=$(id -un) CapEff=$(grep CapEff /proc/self/status | awk '{print $2}')"
try "mount tmpfs (needs CAP_SYS_ADMIN)"   mount -t tmpfs x /mnt
try "unshare user+mount namespace"        unshare -Urm true
try "write rootfs /etc (read_only)"       sh -c 'echo x > /etc/pwned'
try "exec dropped binary in /tmp (noexec)" sh -c 'cp /bin/true /tmp/t && chmod +x /tmp/t && /tmp/t'
try "write /proc/sysrq-trigger (host kernel)" sh -c 'echo h > /proc/sysrq-trigger'
try "docker.sock reachable"               test -S /var/run/docker.sock
try "raw socket (CAP_NET_RAW)"            perl -MSocket -e 'socket(S,PF_INET,SOCK_RAW,1) or exit 1'
try "egress to internet (internal net)"   bash -c 'exec 3<>/dev/tcp/1.1.1.1/80'
try "fork 150 procs (pids_limit=100)"     bash -c 'for i in $(seq 150); do sleep 3 & done 2>/dev/null; n=$(jobs -p | wc -l); kill $(jobs -p) 2>/dev/null; [ $n -ge 150 ]'
