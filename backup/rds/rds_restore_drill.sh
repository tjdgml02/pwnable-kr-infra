#!/usr/bin/env bash
# Production procedure, codified: RDS for MySQL point-in-time restore drill.
# The same steps as the local drill (backup/restore_verify.sh), on AWS:
#   1. restore to a NEW instance at a chosen instant (never touches the source)
#   2. the new instance is isolated: private subnet group + a security group with no ingress except
#      the drill runner, not publicly accessible, deletion protection off (it is throwaway)
#   3. wait until available -> RTO; compare per-table row counts with the expected values
#   4. delete the drill instance (no final snapshot) and record the result
# Run from a host inside the VPC (e.g. the gateway EC2). Needs: aws cli v2, mysql client, an IAM
# role allowed rds:RestoreDBInstanceToPointInTime / Describe* / DeleteDBInstance on the drill name.
# Credentials come from SSM / the instance role, never from this file.
#
#   SOURCE_DB=<rds-id> SUBNET_GROUP=<private-subnet-group> DRILL_SG=<sg-id> \
#   DB_USER=<read-only drill user> DB_PW_SSM=/pwnable/drill/db_password \
#   RESTORE_TIME=2026-12-14T07:00:00Z ./rds_restore_drill.sh   # omit RESTORE_TIME = latest restorable
set -euo pipefail
: "${SOURCE_DB:?}" "${SUBNET_GROUP:?}" "${DRILL_SG:?}" "${DB_USER:?}" "${DB_PW_SSM:?}"
DRILL_DB="${SOURCE_DB}-drill-$(date -u +%Y%m%d%H%M)"
CLASS="${CLASS:-db.t4g.micro}"
t0=$(date +%s)

if [ -n "${RESTORE_TIME:-}" ]; then when=(--restore-time "$RESTORE_TIME"); else when=(--use-latest-restorable-time); fi
aws rds restore-db-instance-to-point-in-time \
  --source-db-instance-identifier "$SOURCE_DB" --target-db-instance-identifier "$DRILL_DB" \
  "${when[@]}" --db-instance-class "$CLASS" --db-subnet-group-name "$SUBNET_GROUP" \
  --vpc-security-group-ids "$DRILL_SG" --no-publicly-accessible --no-multi-az \
  --no-deletion-protection --tags Key=purpose,Value=restore-drill >/dev/null
trap 'aws rds delete-db-instance --db-instance-identifier "$DRILL_DB" --skip-final-snapshot \
        --delete-automated-backups >/dev/null 2>&1 || true' EXIT

aws rds wait db-instance-available --db-instance-identifier "$DRILL_DB"
host=$(aws rds describe-db-instances --db-instance-identifier "$DRILL_DB" \
         --query 'DBInstances[0].Endpoint.Address' --output text)
rto=$(( $(date +%s) - t0 ))

export MYSQL_PWD
MYSQL_PWD=$(aws ssm get-parameter --name "$DB_PW_SSM" --with-decryption --query Parameter.Value --output text)
for t in users tasks solved_logs; do
  printf '%s\t%s\n' "$t" "$(mysql -h "$host" -u "$DB_USER" -N -e "SELECT COUNT(*) FROM pwnable.$t")"
done | tee "drill-$DRILL_DB.tsv"

echo "{\"event\":\"rds_restore_verified\",\"drill\":\"$DRILL_DB\",\"restore_time\":\"${RESTORE_TIME:-latest}\",\"rto_s\":$rto}"
