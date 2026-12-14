# QEMU kernel-exploit category (representative).
# The container's PID 1 is QEMU itself, so a *guest* kernel panic exits QEMU (-no-reboot)
# and therefore the container. That is exactly what the healer has to catch and recover.
FROM alpine:3.20 AS build
RUN apk add --no-cache linux-virt busybox-static cpio
COPY init /rootfs/init
RUN mkdir -p /rootfs/bin /rootfs/proc /rootfs/sys /rootfs/dev /rootfs/root \
 && cp /bin/busybox.static /rootfs/bin/busybox \
 && chmod 755 /rootfs/init \
 && cd /rootfs && find . | cpio -o -H newc | gzip -9 > /initramfs.gz

FROM alpine:3.20
RUN apk add --no-cache qemu-system-x86_64 socat \
 && adduser -D -u 10056 kernel
COPY --from=build /boot/vmlinuz-virt /opt/vm/vmlinuz
COPY --from=build /initramfs.gz /opt/vm/initramfs.gz
COPY start.sh /start.sh
USER kernel
EXPOSE 10004
# exec: QEMU becomes PID 1 so its exit code is the container's exit code.
CMD ["/start.sh"]
