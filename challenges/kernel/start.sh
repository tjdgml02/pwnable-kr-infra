#!/bin/sh
# ttyS0 -> player port 10004 (TCP)      : challenge banner/shell
# ttyS1 -> unix socket (container-only)  : fault-injection hook used by chaos/kernel_panic.sh
# ttyS2 -> stdout                         : guest kernel log -> docker logs -> Promtail -> Loki
# panic=1 + -no-reboot: on guest panic the kernel asks to reboot, QEMU exits instead.
exec qemu-system-x86_64 \
  -m 128M -smp 1 -accel tcg \
  -display none -monitor none -no-reboot \
  -kernel /opt/vm/vmlinuz -initrd /opt/vm/initramfs.gz \
  -append "console=ttyS2 panic=1 oops=panic quiet loglevel=4" \
  -serial tcp:0.0.0.0:10004,server=on,wait=off \
  -serial unix:/run/vm/ctl.sock,server=on,wait=off \
  -serial stdio
