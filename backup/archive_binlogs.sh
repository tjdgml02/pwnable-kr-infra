#!/usr/bin/env bash
# Ship closed binlogs off the DB host. Run periodically: the interval is the RPO ceiling if the
# whole DB host is lost (the RDS equivalent is automated backups + transaction logs every 5 min).
set -euo pipefail
. "$(dirname "$0")/lib.sh"
mkdir -p "$BACKUP_DIR/binlog"
sql "$DB" "FLUSH BINARY LOGS" >/dev/null        # close the current file so it can be copied
n=0
for f in $(sql "$DB" "SHOW BINARY LOGS" | cut -f1); do
  docker cp -q "$DB:/var/lib/mysql/$f" "$BACKUP_DIR/binlog/$f"
  n=$((n + 1))
done
emit binlog_archived files="$n" >&2
