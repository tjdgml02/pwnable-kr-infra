#!/usr/bin/env bash
# Weekly restore drill for the real RDS dumps kept on Saturn (systemd timer: systemd/).
# "It loads" is not enough, so the newest dump is restored into a network-less container
# (restore_verify.sh) and must also be usable and recent:
#   - dump not older than MAX_DUMP_AGE_H      -> catches the dump job silently stopping
#   - required tables present and non-empty
#   - no table shrank > MAX_SHRINK_PCT since the last good drill -> catches partial dumps
#   - newest row within MAX_STALE_H of the dump time -> catches a stale dump / wrong source
# Result goes to Loki ({service="backup"}) -> Grafana alert (observability/grafana/provisioning).
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
DUMP_DIR="${DUMP_DIR:-/srv/backup/rds}"
STATE="${STATE:-/var/lib/restore-drill/last_counts.tsv}"
REQUIRED_TABLES="${REQUIRED_TABLES:-users tasks solved_logs}"
MAX_SHRINK_PCT="${MAX_SHRINK_PCT:-1}"
MAX_STALE_H="${MAX_STALE_H:-48}"
MAX_DUMP_AGE_H="${MAX_DUMP_AGE_H:-192}"
FRESH_SQL="${FRESH_SQL:-SELECT COALESCE(UNIX_TIMESTAMP(MAX(created_at)),0) FROM solved_logs}"

dump=""
for f in "$DUMP_DIR"/*.sql "$DUMP_DIR"/*.sql.gz; do
  [ -f "$f" ] && { [ -z "$dump" ] || [ "$f" -nt "$dump" ]; } && dump="$f"
done
fail() { emit restore_drill_failed reason="$1" file="$(basename "${dump:-none}")" "${@:2}" >&2; exit 1; }
[ -n "$dump" ] || fail no_dump_found
dump_ts=$(date -r "$dump" +%s)
age_h=$(( ($(date +%s) - dump_ts) / 3600 ))
[ "$age_h" -le "$MAX_DUMP_AGE_H" ] || fail dump_too_old age_h="$age_h"

R=$(KEEP_RESTORE=1 REQUIRE_SHA256="${REQUIRE_SHA256:-0}" "$here/restore_verify.sh" "$dump") \
  || fail restore_failed
trap 'docker rm -f "$R" >/dev/null 2>&1 || true' EXIT

counts=$(fingerprint "$R" | cut -f1,2)
for t in $REQUIRED_TABLES; do
  n=$(awk -F'\t' -v t="$t" '$1==t{print $2}' <<< "$counts")
  [ "${n:-0}" -gt 0 ] || fail required_table_empty table="$t"
done
if [ -f "$STATE" ]; then
  while IFS=$'\t' read -r t prev; do
    now=$(awk -F'\t' -v t="$t" '$1==t{print $2}' <<< "$counts")
    [ $(( ${now:-0} * 100 )) -ge $(( prev * (100 - MAX_SHRINK_PCT) )) ] \
      || fail table_shrank table="$t" prev="$prev" now="${now:-0}"
  done < "$STATE"
fi
newest=$(sql "$R" "USE \`$SCHEMA\`; $FRESH_SQL")
stale_h=$(( (dump_ts - newest) / 3600 ))
[ "$stale_h" -le "$MAX_STALE_H" ] || fail data_stale stale_h="$stale_h"

mkdir -p "$(dirname "$STATE")"
printf '%s\n' "$counts" > "$STATE"
emit restore_drill_ok file="$(basename "$dump")" dump_age_h="$age_h" newest_row_lag_h="$stale_h" \
  tables="$(wc -l <<< "$counts" | tr -d ' ')" rows="$(awk -F'\t' '{s+=$2} END{print s}' <<< "$counts")" >&2
