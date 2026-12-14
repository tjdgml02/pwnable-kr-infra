# Interactive-shell category (representative: fd).
# Legacy ran this --privileged so loader.sh could `unshare -m` + mount a tmpfs per connection.
# Here the container *is* the isolation boundary: no privileged, cap_drop ALL (+SETUID/SETGID only
# so root can drop to the player uid), read-only rootfs, /tmp tmpfs noexec, pids/memory limits.
FROM ubuntu:22.04
RUN dpkg --add-architecture i386 \
 && apt-get update && apt-get install -y --no-install-recommends libc6:i386 perl \
 && rm -rf /var/lib/apt/lists/* \
 && useradd -u 1001 -m fd && useradd -u 1101 -M fd_pwn
COPY fd fd.c /home/fd/
COPY flag /home/fd/flag
COPY super.pl /super.pl
# fd is setgid fd_pwn -> only the binary can read the flag. (This is why this category cannot use
# no-new-privileges: it would neutralise the setgid bit the challenge depends on.)
RUN chown root:fd_pwn /home/fd/fd /home/fd/flag && chmod 2555 /home/fd/fd \
 && chmod 440 /home/fd/flag && chmod 555 /home/fd
EXPOSE 10001
CMD ["perl", "/super.pl"]
