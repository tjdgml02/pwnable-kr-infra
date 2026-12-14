"""Ultra-light L4 log shipper: tail nginx stream JSON log -> Loki push API (stdlib only).

Runs on the 1.8 GiB gateway under systemd MemoryMax=32M, so no Promtail/agent binary is needed.
Survives logrotate (re-opens on inode change). Batches up to 200 lines / 2 s.
"""
import json
import os
import time
import urllib.request

LOG = os.getenv("L4_LOG", "/var/log/nginx/l4_access.log")
LOKI = os.getenv("LOKI_URL", "http://127.0.0.1:3100") + "/loki/api/v1/push"  # via SSH tunnel to Saturn
LABELS = {"job": "gateway-l4", "host": os.uname().nodename}


def push(lines):
    body = {"streams": [{"stream": LABELS, "values": [[str(time.time_ns()), l] for l in lines]}]}
    req = urllib.request.Request(LOKI, json.dumps(body).encode(), {"Content-Type": "application/json"})
    urllib.request.urlopen(req, timeout=5)


def follow(path, from_end=True, idle=0.5):
    """Yield lines (or None when idle). Drains the old file before switching after logrotate."""
    f = None
    while True:
        if f is None:
            try:
                f = open(path)
            except FileNotFoundError:
                time.sleep(1)
                continue
            if from_end:
                f.seek(0, os.SEEK_END)
            from_end = False  # after a rotation, read the new file from its start
        line = f.readline()
        if line:
            yield line.rstrip("\n")
            continue
        try:
            rotated = os.stat(path).st_ino != os.fstat(f.fileno()).st_ino
        except FileNotFoundError:
            rotated = True
        if rotated:
            f.close()
            f = None
            continue
        yield None
        time.sleep(idle)


def main():
    batch, last = [], time.time()
    for line in follow(LOG):
        if line:
            batch.append(line)
        if batch and (len(batch) >= 200 or time.time() - last > 2):
            try:
                push(batch)
                batch = []
            except OSError as e:  # Loki/tunnel down: keep at most 5k lines, drop oldest
                print(f"push failed: {e}", flush=True)
                batch = batch[-5000:]
            last = time.time()


def _selftest():
    import tempfile
    d = tempfile.mkdtemp()
    p = os.path.join(d, "a.log")
    open(p, "w").write("old\n")
    g = follow(p, idle=0)
    assert next(g) is None                      # starts at end: "old" skipped
    open(p, "a").write("one\n")
    assert next(g) == "one"
    os.rename(p, p + ".1")                      # logrotate
    open(p + ".1", "a").write("late\n")         # written to old file before nginx reopens
    open(p, "w").write("two\n")
    got = [next(g) for _ in range(4)]
    assert [x for x in got if x] == ["late", "two"], got
    print("selftest ok")


if __name__ == "__main__":
    _selftest() if os.getenv("SELFTEST") else main()
