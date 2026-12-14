#!/usr/bin/env bash
# Restore drill in an ISOLATED container (--network none: it can't be reached by, or write to,
# anything else), then prove the data is what we expect.
#   restore_verify.sh <dump.sql[.gz]> [stop_datetime_utc] [expected_fingerprint_file]
#   - stop_datetime given -> replay archived binlogs from the dump's position up to that instant
#     (point-in-time recovery, e.g. "just before the DROP TABLE").
#   - expected file given  -> per-table row count + CHECKSUM TABLE must match exactly.
# KEEP_RESTORE=1 leaves the container running (name printed on stdout) to copy data back.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
dump="$1"; stop="${2:-}"; expect="${3:-}"
t0=$(date +%s)
fail() { emit restore_failed reason="$1" file="$(basename "$dump")" >&2; exit 1; }
cat_dump() { case "$dump" in *.gz) gunzip -c "$dump" ;; *) cat "$dump" ;; esac; }

# 1) integrity: a corrupted / truncated backup must be rejected before it is ever loaded.
#    REQUIRE_SHA256=0 for dumps produced elsewhere without a .sha256 (e.g. copied in from RDS);
#    the "Dump completed" trailer still catches a dump cut off mid-transfer.
if [ -f "$dump.sha256" ]; then
  (cd "$(dirname "$dump")" && shasum -a 256 -c "$(basename "$dump").sha256" >/dev/null 2>&1) \
    || fail checksum_mismatch
elif [ "${REQUIRE_SHA256:-1}" = 1 ]; then
  fail checksum_missing
fi
case "$dump" in *.gz) gzip -t "$dump" 2>/dev/null || fail gzip_corrupt ;; esac
grep -q '^-- Dump completed' <<< "$(cat_dump | tail -n 1)" || fail dump_truncated

# 2) fresh, isolated MySQL
R="toss-restore-$(date +%s)"
docker run -d --rm --network none --name "$R" -e MYSQL_ROOT_PASSWORD="$DB_PW" "$MYSQL_IMAGE" \
  --skip-log-bin >/dev/null
ok=0
# always clean up on failure; on success keep it only if KEEP_RESTORE=1
trap '[ "$ok" = 1 ] && [ "${KEEP_RESTORE:-0}" = 1 ] || docker rm -f "$R" >/dev/null 2>&1 || true' EXIT
# the entrypoint first runs a temporary server (port: 0); wait for the real one (port: 3306)
# (no `docker logs | grep -q` pipe: grep -q exits early -> SIGPIPE -> pipefail reports "not ready")
ready() { grep -q 'ready for connections.*port: 3306' <<< "$(docker logs "$R" 2>&1)"; }
for _ in $(seq 300); do ready && break; sleep 1; done
ready || fail restore_db_not_ready

# 3) load the full backup (into $SCHEMA when the dump has no CREATE DATABASE/USE of its own)
sql "$R" "CREATE DATABASE IF NOT EXISTS \`$SCHEMA\`" || fail load_error
cat_dump | docker exec -i -e MYSQL_PWD="$DB_PW" "$R" mysql -uroot "$SCHEMA" || fail load_error

# 4) optional point-in-time replay
if [ -n "$stop" ]; then
  # set +o pipefail: head closing the pipe early (SIGPIPE to gunzip) is expected here
  pos=$(set +o pipefail; cat_dump | head -n 50 | sed -n "s/.*SOURCE_LOG_FILE='\([^']*\)', SOURCE_LOG_POS=\([0-9]*\).*/\1 \2/p")
  [ -n "$pos" ] || fail no_binlog_position_in_dump
  first=${pos% *}; start=${pos#* }
  files=()
  for p in "$BACKUP_DIR"/binlog/binlog.[0-9]*; do
    f=$(basename "$p"); [[ "$f" < "$first" ]] || files+=("$f")
  done
  [ "${#files[@]}" -gt 0 ] || fail binlog_missing
  # The official mysql:8.4 image no longer ships mysqlbinlog, so decode with a throwaway
  # (network-less, read-only mount) Percona 8.4 container and pipe the SQL into the restore DB.
  # pipefail is on: a decoder failure must fail the drill, not silently replay nothing.
  # binlogs stay 0640 (they contain data); the decoder runs as root instead of loosening them.
  docker run --rm --network none --user 0:0 -v "$BACKUP_DIR/binlog:/binlog:ro" -w /binlog \
      --entrypoint mysqlbinlog "$BINLOG_TOOL_IMAGE" \
      --start-position="$start" --stop-datetime="$stop" "${files[@]}" \
    | docker exec -i -e MYSQL_PWD="$DB_PW" "$R" mysql -uroot \
    || fail binlog_replay_error
fi

# 5) verify
got=$(fingerprint "$R")
if [ -n "$expect" ]; then
  diff <(printf '%s\n' "$got") "$expect" >&2 || fail fingerprint_mismatch
fi
emit restore_verified file="$(basename "$dump")" point_in_time="${stop:-backup_time}" \
  tables="$(printf '%s\n' "$got" | wc -l | tr -d ' ')" \
  rows="$(printf '%s\n' "$got" | awk -F'\t' '{s+=$2} END{print s}')" \
  fingerprint_match="$([ -n "$expect" ] && echo true || echo not_checked)" \
  rto_s="$(( $(date +%s) - t0 ))" >&2
ok=1
echo "$R"
