# DEV Identity DB V4~V6 one-shot task (RPL-548). Runs inside the ECS task as: sh -c "<this file>".
# action = check: read-only verdict only. action = migrate: the same verdict first, then Flyway migrate to V6 and the
# same verdict again. Success is printed only when every step passed (VERDICT=PASS is the last line of a passing run).
# Inputs (environment, set by identity-db-task.tf; passwords come from ECS secrets as IDENTITY_DB_PASSWORD):
#   IDENTITY_DB_ACTION, IDENTITY_EXPECTED_VERSION (3..6), IDENTITY_EXPECTED_OWNER, IDENTITY_DB_USER,
#   IDENTITY_MIGRATION_SHA (40-hex platform-services commit), IDENTITY_MIGRATION_SHA256 ("V1__x.sql:<sha256>,...").
#   PGHOST PGPORT PGDATABASE PGSSLMODE PGSSLROOTCERT PGCONNECT_TIMEOUT PGOPTIONS RDS_CA_URL are set by the task definition.
#   IDENTITY_DB_WORKDIR (default /tmp) and IDENTITY_DB_RETRY_SLEEP (default 15) exist for the script tests only.
# Never printed: host, user name, password, SQL row values. Only fixed labels, counts, versions and checksums are printed.

WORK="${IDENTITY_DB_WORKDIR:-/tmp}"
STATE=FAIL
trap 'if [ "$STATE" = PASS ]; then echo "VERDICT=PASS"; else echo "VERDICT=FAIL"; fi' EXIT
set -eu

die() { echo "STOP: $*"; exit 1; }

# --- input checks (the task definition validates these too; the script fails closed on its own) ---
case "${IDENTITY_DB_ACTION:-}" in check|migrate) ;; *) die "action must be check or migrate" ;; esac
case "${IDENTITY_EXPECTED_VERSION:-}" in 3|4|5|6) ;; *) die "expected version must be 3..6" ;; esac
if [ "$IDENTITY_DB_ACTION" = migrate ] && [ "$IDENTITY_EXPECTED_VERSION" = 6 ]; then
  die "migrate needs the version before the run (3..5); 6 means nothing to apply"
fi
[ -n "${IDENTITY_DB_USER:-}" ] || die "db user is missing"
[ -n "${IDENTITY_DB_PASSWORD:-}" ] || die "password is missing"
[ -n "${IDENTITY_EXPECTED_OWNER:-}" ] || die "expected owner is missing"
[ -n "${PGHOST:-}" ] || die "host is missing"

for tool in psql wget sha256sum; do
  command -v "$tool" >/dev/null 2>&1 || die "required tool missing: $tool"
done
if [ "$IDENTITY_DB_ACTION" = migrate ]; then
  command -v flyway >/dev/null 2>&1 || die "required tool missing: flyway"
  case "$IDENTITY_MIGRATION_SHA" in *[!0-9a-f]*|"") die "migration commit must be a lowercase 40-hex SHA" ;; esac
  [ "${#IDENTITY_MIGRATION_SHA}" -eq 40 ] || die "migration commit must be 40 hex characters"
fi

# The password is passed to psql and flyway through the environment only, never as an argument, and the input is dropped.
export PGUSER="$IDENTITY_DB_USER"
export PGPASSWORD="$IDENTITY_DB_PASSWORD"
export FLYWAY_PASSWORD="$IDENTITY_DB_PASSWORD"
export FLYWAY_USER="$IDENTITY_DB_USER"
unset IDENTITY_DB_PASSWORD

# --- RDS CA bundle (fail closed) ---
wget -q -O "$WORK/rds-ca.pem" "$RDS_CA_URL" || die "RDS CA bundle download failed"
[ -s "$WORK/rds-ca.pem" ] || die "RDS CA bundle is empty"
export PGSSLROOTCERT="$WORK/rds-ca.pem"

# --- one psql call. Only exit code 2 (no connection, Aurora waking up) is retried: 3 tries, 60s connect timeout each,
# and a 900s overall cap so the task never holds a DB connection for long. Any SQL error (exit 3) is final.
DEADLINE=$(( $(date +%s) + 900 ))
SLEEP_SECONDS="${IDENTITY_DB_RETRY_SLEEP:-15}"
run_psql() {
  attempt=1
  while :; do
    rc=0
    psql -X -q -v ON_ERROR_STOP=1 "$@" || rc=$?
    if [ "$rc" -ne 2 ]; then return "$rc"; fi
    if [ "$attempt" -ge 3 ] || [ "$(date +%s)" -ge "$DEADLINE" ]; then return 2; fi
    attempt=$((attempt + 1))
    sleep "$SLEEP_SECONDS"
  done
}

# --- the read-only verdict (one READ ONLY transaction). Info rows print fixed labels and counts only.
# The DO block raises when the state is not exactly "versions 1..E succeeded, objects match E, owner matches".
cat > "$WORK/identity-check.sql" <<'SQL'
\set ON_ERROR_STOP on
START TRANSACTION READ ONLY;
SET LOCAL lock_timeout = '3s';
SET LOCAL statement_timeout = '30s';
SELECT set_config('identity.expected_version', :'expected_version', true) AS set_expected_version;
SELECT set_config('identity.expected_owner', :'expected_owner', true) AS set_expected_owner;
SELECT version, success, checksum FROM identity.flyway_schema_history ORDER BY installed_rank DESC LIMIT 20;
SELECT count(*) FILTER (WHERE NOT success) AS flyway_failed_rows FROM identity.flyway_schema_history;
SELECT s.ord, s.label, count(a.st) AS count FROM (VALUES (1, 'ACTIVE'), (2, 'INACTIVE'), (3, 'SUSPENDED'), (4, 'WITHDRAWN'), (5, '기타')) AS s(ord, label) LEFT JOIN (SELECT CASE WHEN status IN ('ACTIVE', 'INACTIVE', 'SUSPENDED', 'WITHDRAWN') THEN status ELSE '기타' END AS st FROM identity.platform_accounts) AS a ON a.st = s.label GROUP BY s.ord, s.label ORDER BY s.ord;
SELECT conname, convalidated, pg_get_constraintdef(oid) AS definition FROM pg_constraint WHERE connamespace = 'identity'::regnamespace AND conname IN ('platform_accounts_status_check', 'platform_accounts_dev_ai_access_check');
SELECT CASE WHEN EXISTS (SELECT 1 FROM pg_attribute WHERE attrelid = 'identity.platform_accounts'::regclass AND attname = 'version' AND NOT attisdropped) THEN '있음' ELSE '없음' END AS version_column,
       CASE WHEN EXISTS (SELECT 1 FROM pg_attribute WHERE attrelid = 'identity.platform_accounts'::regclass AND attname = 'dev_ai_access' AND NOT attisdropped) THEN '있음' ELSE '없음' END AS dev_ai_access_column,
       CASE WHEN to_regclass('identity.shared_signup') IS NOT NULL THEN '있음' ELSE '없음' END AS shared_signup_table,
       CASE WHEN EXISTS (SELECT 1 FROM pg_tables WHERE schemaname = 'identity' AND tablename = 'platform_accounts' AND tableowner = current_setting('identity.expected_owner')) THEN '기대 소유자' ELSE '다른 소유자' END AS platform_accounts_owner;
SELECT count(*) FILTER (WHERE xact_start IS NOT NULL AND now() - xact_start > interval '60 seconds') AS open_transactions_over_60s FROM pg_stat_activity WHERE pid IS DISTINCT FROM pg_backend_pid() AND datname = current_database();
DO $verdict$
DECLARE
  e int := current_setting('identity.expected_version')::int;
  fails text := '';
  n int;
BEGIN
  IF EXISTS (SELECT 1 FROM identity.flyway_schema_history WHERE NOT success) THEN fails := fails || ' failed-history-row;'; END IF;
  IF EXISTS (SELECT 1 FROM identity.flyway_schema_history WHERE version ~ '^[0-9]+$' AND version::int > e) THEN fails := fails || ' history-above-expected;'; END IF;
  SELECT count(DISTINCT version::int) INTO n FROM identity.flyway_schema_history WHERE success AND version ~ '^[1-9][0-9]*$' AND version::int BETWEEN 1 AND e;
  IF n <> e THEN fails := fails || ' versions-1-to-expected-not-all-success;'; END IF;
  IF EXISTS (SELECT 1 FROM pg_attribute WHERE attrelid = 'identity.platform_accounts'::regclass AND attname = 'version' AND NOT attisdropped) IS DISTINCT FROM (e >= 4) THEN fails := fails || ' version-column-mismatch;'; END IF;
  IF EXISTS (SELECT 1 FROM pg_attribute WHERE attrelid = 'identity.platform_accounts'::regclass AND attname = 'dev_ai_access' AND NOT attisdropped) IS DISTINCT FROM (e >= 5) THEN fails := fails || ' dev-ai-access-column-mismatch;'; END IF;
  IF EXISTS (SELECT 1 FROM pg_constraint WHERE connamespace = 'identity'::regnamespace AND conname = 'platform_accounts_dev_ai_access_check') IS DISTINCT FROM (e >= 5) THEN fails := fails || ' dev-ai-access-check-mismatch;'; END IF;
  IF (to_regclass('identity.shared_signup') IS NOT NULL) IS DISTINCT FROM (e >= 6) THEN fails := fails || ' shared-signup-table-mismatch;'; END IF;
  IF (to_regproc('identity.shared_signup_guard_update') IS NOT NULL) IS DISTINCT FROM (e >= 6) THEN fails := fails || ' shared-signup-function-mismatch;'; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE connamespace = 'identity'::regnamespace AND conname = 'platform_accounts_status_check') THEN fails := fails || ' status-check-missing;'; END IF;
  IF EXISTS (SELECT 1 FROM pg_constraint WHERE connamespace = 'identity'::regnamespace AND conname = 'platform_accounts_status_check' AND pg_get_constraintdef(oid) LIKE '%WITHDRAWN%') IS DISTINCT FROM (e >= 4) THEN fails := fails || ' status-check-version-mismatch;'; END IF;
  IF EXISTS (SELECT 1 FROM pg_constraint WHERE connamespace = 'identity'::regnamespace AND conname IN ('platform_accounts_status_check', 'platform_accounts_dev_ai_access_check') AND NOT convalidated) THEN fails := fails || ' constraint-not-validated;'; END IF;
  IF EXISTS (SELECT 1 FROM identity.platform_accounts WHERE status NOT IN ('ACTIVE', 'INACTIVE', 'SUSPENDED', 'WITHDRAWN')) THEN fails := fails || ' status-outside-allowed-values;'; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_tables WHERE schemaname = 'identity' AND tablename = 'platform_accounts' AND tableowner = current_setting('identity.expected_owner')) THEN fails := fails || ' owner-mismatch;'; END IF;
  IF EXISTS (SELECT 1 FROM pg_stat_activity WHERE xact_start IS NOT NULL AND now() - xact_start > interval '60 seconds' AND pid IS DISTINCT FROM pg_backend_pid() AND datname = current_database()) THEN fails := fails || ' long-transaction;'; END IF;
  IF fails <> '' THEN RAISE EXCEPTION 'verdict: expected version % not met:%', e, fails; END IF;
END
$verdict$;
COMMIT;
SQL

verdict_check() {
  # $1 = expected version. A non-zero psql exit (including the DO block raise) makes the whole task fail.
  run_psql -f "$WORK/identity-check.sql" -v expected_version="$1" -v expected_owner="$IDENTITY_EXPECTED_OWNER"
}

echo "STEP action=$IDENTITY_DB_ACTION expected_version=$IDENTITY_EXPECTED_VERSION schema=identity"
verdict_check "$IDENTITY_EXPECTED_VERSION" || die "read-only verdict did not match the expected version (no change made)"

if [ "$IDENTITY_DB_ACTION" = check ]; then
  echo "STEP check passed"
  STATE=PASS
  exit 0
fi

# --- migrate: fetch the exact V1..V6 files from the pinned commit and verify each sha256 before Flyway sees them ---
MIG_DIR="$WORK/identity-migration"
rm -rf "$MIG_DIR"
mkdir -p "$MIG_DIR"
printf '%s\n' "$IDENTITY_MIGRATION_SHA256" | tr ',' '\n' > "$WORK/identity-migration-list.txt"
count=0
while IFS=: read -r name want; do
  case "$name" in V[1-6]__*.sql) ;; *) die "unexpected migration name" ;; esac
  case "$name" in */*) die "unexpected migration path" ;; esac
  case "$want" in *[!0-9a-f]*|"") die "sha256 must be lowercase hex" ;; esac
  [ "${#want}" -eq 64 ] || die "sha256 must be 64 hex characters"
  wget -q -O "$MIG_DIR/$name" "https://raw.githubusercontent.com/ranikun-labs/platform-services/$IDENTITY_MIGRATION_SHA/platform-core/identity/src/main/resources/db/migration/$name" || die "migration file download failed"
  got="$(sha256sum "$MIG_DIR/$name" | cut -d' ' -f1)"
  [ "$got" = "$want" ] || die "migration file sha256 mismatch (nothing applied)"
  count=$((count + 1))
done < "$WORK/identity-migration-list.txt"
[ "$count" -eq 6 ] || die "exactly six migration files are required"
echo "STEP migration files verified count=$count commit=$IDENTITY_MIGRATION_SHA"

# Flyway: no clean, no baseline, no create-schema, no out-of-order, target 6, lock_timeout 3s on every connection.
export FLYWAY_URL="jdbc:postgresql://$PGHOST:${PGPORT:-5432}/$PGDATABASE?sslmode=verify-full&sslrootcert=$PGSSLROOTCERT"
export FLYWAY_SCHEMAS=identity
export FLYWAY_LOCATIONS="filesystem:$MIG_DIR"
export FLYWAY_TARGET=6
export FLYWAY_CLEAN_DISABLED=true
export FLYWAY_CREATE_SCHEMAS=false
export FLYWAY_BASELINE_ON_MIGRATE=false
export FLYWAY_OUT_OF_ORDER=false
export FLYWAY_VALIDATE_ON_MIGRATE=true
export FLYWAY_CONNECT_RETRIES=6
export FLYWAY_CONNECT_RETRIES_INTERVAL=10
export FLYWAY_INIT_SQL="SET lock_timeout = '3s';"

flyway migrate || die "flyway migrate failed (check the history rows before any retry)"

# Verify after apply: versions 1..6 success, objects of V4..V6 present, owner and constraints as expected.
verdict_check 6 || die "post-apply verdict failed (versions and objects must be reviewed)"
echo "STEP migrate applied and verified: versions 1..6"
STATE=PASS
exit 0
