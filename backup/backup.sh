#!/usr/bin/env bash
# Full logical backup: consistent snapshot (--single-transaction) + the binlog position it
# corresponds to (--source-data=2), so binlogs can be replayed on top of it (point-in-time).
# Writes data/full-<ts>.sql.gz + .sha256, keeps the newest $KEEP. Prints the backup path.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
mkdir -p "$BACKUP_DIR"
ts=$(date -u +%Y%m%dT%H%M%SZ)
out="$BACKUP_DIR/full-$ts.sql.gz"
t0=$(date +%s)

if ! docker exec -e MYSQL_PWD="$DB_PW" "$DB" mysqldump -uroot --single-transaction --source-data=2 \
      --routines --triggers --databases "$SCHEMA" | gzip > "$out.part"; then
  rm -f "$out.part"
  emit backup_failed reason=mysqldump_error >&2
  exit 1
fi
mv "$out.part" "$out"   # never leave a half-written file that looks like a valid backup
(cd "$BACKUP_DIR" && shasum -a 256 "$(basename "$out")" > "$(basename "$out").sha256")

# shellcheck disable=SC2012  # names are our own timestamped files
ls -1t "$BACKUP_DIR"/full-*.sql.gz | tail -n +"$((KEEP + 1))" | while read -r old; do
  rm -f "$old" "$old.sha256"
done

emit backup_ok file="$(basename "$out")" bytes="$(wc -c < "$out" | tr -d ' ')" \
  duration_s="$(( $(date +%s) - t0 ))" >&2
echo "$out"
