#!/usr/bin/env bash
# Shared settings for backup.sh / archive_binlogs.sh / restore_verify.sh (sourced, not executed).
DB="${DB:-toss-db-1}"
DB_PW="${DB_ROOT_PASSWORD:-local-only}"
SCHEMA="${SCHEMA:-pwnable}"
BACKUP_DIR="${BACKUP_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/data}"
KEEP="${KEEP:-7}"                       # retention: newest N full backups
LOKI="${LOKI:-http://127.0.0.1:3100}"
MYSQL_IMAGE="${MYSQL_IMAGE:-mysql:8.4}"
BINLOG_TOOL_IMAGE="${BINLOG_TOOL_IMAGE:-percona/percona-server:8.4}"   # only for mysqlbinlog

sql() {  # sql <container> <query>
  docker exec -e MYSQL_PWD="$DB_PW" "$1" mysql -uroot -N -B -e "$2"
}

# One JSON line per event on stdout, also pushed to Loki ({service="backup"}) so drills show up in
# Grafana next to the healer events. Loki being down must never fail a backup.
emit() {  # emit <event> key=value ...
  local ev="$1"; shift
  local line
  line=$(python3 -c 'import json,sys,datetime
d={"ts":datetime.datetime.now(datetime.timezone.utc).isoformat(),"event":sys.argv[1]}
d.update(a.split("=",1) for a in sys.argv[2:]); print(json.dumps(d))' "$ev" "$@")
  echo "$line"
  python3 -c 'import json,sys,time
print(json.dumps({"streams":[{"stream":{"service":"backup","event":sys.argv[1]},
  "values":[[str(time.time_ns()),sys.argv[2]]]}]}))' "$ev" "$line" |
    curl -s -m 3 -o /dev/null -H 'Content-Type: application/json' --data-binary @- \
      "$LOKI/loki/api/v1/push" || true
}

# fingerprint <container>: "table<TAB>rows<TAB>checksum" per table, sorted -> diff-able
fingerprint() {
  local t
  for t in $(sql "$1" "SELECT table_name FROM information_schema.tables WHERE table_schema='$SCHEMA' ORDER BY 1"); do
    printf '%s\t%s\t%s\n' "$t" \
      "$(sql "$1" "SELECT COUNT(*) FROM \`$SCHEMA\`.\`$t\`")" \
      "$(sql "$1" "CHECKSUM TABLE \`$SCHEMA\`.\`$t\`" | cut -f2)"
  done
}
