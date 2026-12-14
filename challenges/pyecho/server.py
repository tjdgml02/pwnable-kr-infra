"""Python-category challenge stand-in: a line echo service.

Deliberate operational bug: a line is buffered *unbounded* until '\n'. A client streaming hundreds
of MB without a newline grows PID 1 past the cgroup memory limit -> kernel OOM-kills it ->
container exits with OOMKilled=true. chaos/oom.sh uses this to reproduce the OOM incident.
"""
import socketserver


class Echo(socketserver.StreamRequestHandler):
    def handle(self):
        self.wfile.write(b"=== [ pyecho ] say something ===\n")
        buf = b""
        while chunk := self.request.recv(1 << 20):
            buf += chunk  # ponytail: intentionally unbounded (OOM chaos target); real fix = cap line length
            while b"\n" in buf:
                line, buf = buf.split(b"\n", 1)
                self.wfile.write(b"echo: " + line[:200] + b"\n")


class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True


if __name__ == "__main__":
    print("pyecho: listening on 10002")
    Server(("0.0.0.0", 10002), Echo).serve_forever()
