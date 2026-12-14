#!/usr/bin/env bash
# Daily off-site copy of the production RDS: a logical dump pulled onto Saturn (campus), so a copy
# survives even if the AWS account itself is lost. RDS automated backups/PITR stay the first line;
# this is the second copy, and saturn_drill.sh restores it every morning to prove it is usable.
#   - consistent snapshot without locking writers (--single-transaction, InnoDB)
#   - written to .part, accepted only if the dump finished ("-- Dump completed") -> never a
#     half-written file that looks like a backup
#   - sha256 next to it, newest $KEEP kept, result to Loki ({service="backup"}) -> Grafana alert
# Credentials: a root-only (0600) MySQL option file for a read-only backup user, never in this file
# or on the command line:
#   [client]  host=<rds endpoint>  port=3306  user=backup_ro  password=...  ssl-mode=REQUIRED
#   GRANT SELECT, SHOW VIEW, TRIGGER, EVENT ON pwnable.* TO 'backup_ro'@'%';
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
. "$here/lib.sh"
CNF="${CNF:-/etc/toss/rds-backup.cnf}"
DUMP_DIR="${DUMP_DIR:-/srv/backup/rds}"
KEEP="${KEEP:-14}"
DOCKER_NET="${DOCKER_NET:-host}"        # host: reach RDS through Saturn's tunnel/route

[ -r "$CNF" ] || { emit rds_dump_failed reason=no_credentials >&2; exit 1; }
mkdir -p "$DUMP_DIR"
ts=$(date -u +%Y%m%dT%H%M%SZ)
out="$DUMP_DIR/$SCHEMA-$ts.sql.gz"
t0=$(date +%s)
fail() { rm -f "$out.part"; emit rds_dump_failed reason="$1" >&2; exit 1; }

# The option file goes in on stdin (kept off argv/env and off the image), mysqldump writes stdout.
docker run --rm -i --network "$DOCKER_NET" "$MYSQL_IMAGE" sh -c '
  umask 077; cat > /tmp/rds.cnf
  exec mysqldump --defaults-extra-file=/tmp/rds.cnf --single-transaction --set-gtid-purged=OFF \
    --no-tablespaces --routines --triggers --events --databases "$1"' _ "$SCHEMA" < "$CNF" \
  | gzip > "$out.part" || fail mysqldump_error
grep -q '^-- Dump completed' <<< "$(gunzip -c "$out.part" | tail -n 1)" || fail dump_truncated
mv "$out.part" "$out"
(cd "$DUMP_DIR" && shasum -a 256 "$(basename "$out")" > "$(basename "$out").sha256")

# shellcheck disable=SC2012  # names are our own timestamped files
ls -1t "$DUMP_DIR/$SCHEMA"-*.sql.gz | tail -n +"$((KEEP + 1))" | while read -r old; do
  rm -f "$old" "$old.sha256"
done

emit rds_dump_ok file="$(basename "$out")" bytes="$(wc -c < "$out" | tr -d ' ')" \
  duration_s="$(( $(date +%s) - t0 ))" >&2
echo "$out"
