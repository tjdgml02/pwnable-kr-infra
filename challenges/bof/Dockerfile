# Pure-binary category (representative: bof). socat forks one process per connection, already
# running as the unprivileged bof_pwn user -> cap_drop ALL + no-new-privileges apply cleanly.
FROM ubuntu:22.04
RUN dpkg --add-architecture i386 \
 && apt-get update && apt-get install -y --no-install-recommends libc6:i386 socat \
 && rm -rf /var/lib/apt/lists/* \
 && useradd -u 1003 -m bof_pwn
COPY bof flag /home/bof_pwn/
RUN chown -R root:bof_pwn /home/bof_pwn && chmod 550 /home/bof_pwn/bof && chmod 440 /home/bof_pwn/flag
USER bof_pwn
WORKDIR /home/bof_pwn
EXPOSE 10003
CMD ["socat", "-d", "TCP-LISTEN:10003,reuseaddr,fork", "EXEC:/usr/bin/timeout -k 5 300 /home/bof_pwn/bof,pty,stderr,setsid,sigint,sane,echo=0"]
