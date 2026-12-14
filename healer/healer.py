"""Self-healing daemon for challenge containers (stdlib only).

Every INTERVAL seconds, for each container labelled toss.chall=1:
  L1  state    : not running -> restart (reason: OOMKilled / exit code)
  L2  E2E probe: connect to <container>:<toss.port>, send "\\n", expect any banner bytes.
                 FAIL_THRESHOLD consecutive failures -> restart (catches "running but hung").
Circuit breaker: at most MAX_RESTARTS_PER_CYCLE restarts per cycle; the rest are deferred, so a
host-wide problem (e.g. memory pressure) cannot turn into a restart storm.
Every action is one JSON line on stdout -> docker logs -> Promtail -> Loki -> Grafana.
Optional Discord alert via DISCORD_WEBHOOK_URL.
"""
import http.client
import json
import os
import socket
import time
import urllib.request
from datetime import datetime, timezone

INTERVAL = float(os.getenv("INTERVAL", "5"))
FAIL_THRESHOLD = int(os.getenv("FAIL_THRESHOLD", "2"))
MAX_RESTARTS_PER_CYCLE = int(os.getenv("MAX_RESTARTS_PER_CYCLE", "3"))
PROBE_TIMEOUT = float(os.getenv("PROBE_TIMEOUT", "5"))
WEBHOOK = os.getenv("DISCORD_WEBHOOK_URL", "")


def log(event, **kw):
    print(json.dumps({"ts": datetime.now(timezone.utc).isoformat(), "event": event, **kw}), flush=True)


class DockerSock(http.client.HTTPConnection):
    def __init__(self):
        super().__init__("docker")

    def connect(self):
        self.sock = socket.socket(socket.AF_UNIX)
        self.sock.connect("/var/run/docker.sock")


def docker(method, path):
    c = DockerSock()
    c.request(method, path)
    r = c.getresponse()
    body = r.read()
    c.close()
    if r.status >= 400:
        raise RuntimeError(f"docker {method} {path}: {r.status} {body[:200]!r}")
    return json.loads(body) if body else None


def probe(host, port):
    try:
        with socket.create_connection((host, port), timeout=PROBE_TIMEOUT) as s:
            s.sendall(b"\n")
            return bool(s.recv(256))
    except OSError:
        return False


def alert(text):
    if not WEBHOOK:
        return
    try:
        req = urllib.request.Request(WEBHOOK, json.dumps({"content": text}).encode(),
                                     {"Content-Type": "application/json"})
        urllib.request.urlopen(req, timeout=5)
    except OSError as e:
        log("alert_failed", error=str(e))


def since(ts):
    # Docker timestamps: 2026-12-14T06:09:01.123456789Z -> trim nanoseconds for fromisoformat
    t = datetime.fromisoformat(ts[:26].rstrip("Z") + "+00:00")
    return (datetime.now(timezone.utc) - t).total_seconds()


def main():
    fails = {}    # name -> consecutive probe failures
    pending = {}  # name -> (restart time, reason): waiting for first healthy probe to log MTTR
    log("healer_started", interval=INTERVAL, fail_threshold=FAIL_THRESHOLD,
        max_restarts_per_cycle=MAX_RESTARTS_PER_CYCLE)
    while True:
        filt = urllib.request.quote(json.dumps({"label": ["toss.chall=1"]}))
        todo = []
        for c in docker("GET", f"/containers/json?all=1&filters={filt}"):
            name = c["Names"][0].lstrip("/")
            info = docker("GET", f"/containers/{c['Id']}/json")
            st, labels = info["State"], info["Config"]["Labels"]
            if not st["Running"]:
                reason = "OOMKilled" if st["OOMKilled"] else f"exited(code={st['ExitCode']})"
                down_s = since(st["FinishedAt"]) if st["FinishedAt"][:4] > "0001" else 0.0
                todo.append((name, c["Id"], reason, st["OOMKilled"], st["ExitCode"], down_s))
                continue
            booting = since(st["StartedAt"]) < float(labels.get("toss.grace", "10"))
            if probe(name, int(labels["toss.port"])):
                fails[name] = 0
                if name in pending:
                    t0, reason = pending.pop(name)
                    log("heal_recovered", container=name, reason=reason, mttr_s=round(time.time() - t0, 1))
                    alert(f"✅ {name} recovered ({reason}) in {time.time() - t0:.1f}s")
                continue
            if booting:
                continue  # failures during boot don't count (QEMU guests boot slowly under TCG)
            fails[name] = fails.get(name, 0) + 1
            log("probe_failed", container=name, consecutive=fails[name])
            if fails[name] >= FAIL_THRESHOLD:
                todo.append((name, c["Id"], "e2e_banner_timeout", False, None, 0.0))

        for i, (name, cid, reason, oom, code, down_s) in enumerate(todo):
            if i >= MAX_RESTARTS_PER_CYCLE:
                log("circuit_breaker_deferred", container=name, reason=reason,
                    limit=MAX_RESTARTS_PER_CYCLE, queued=len(todo))
                continue
            log("heal_restart", container=name, reason=reason, oom_killed=oom, exit_code=code,
                detect_s=round(down_s, 1))
            alert(f"🚨 {name} down ({reason}) -> restarting")
            try:
                docker("POST", f"/containers/{cid}/restart?t=3")
                fails[name] = 0
                # MTTR clock starts when the container actually died (FinishedAt), not at detection
                pending[name] = (time.time() - down_s, reason)
            except RuntimeError as e:
                log("heal_failed", container=name, error=str(e))
        time.sleep(INTERVAL)


if __name__ == "__main__":
    main()
