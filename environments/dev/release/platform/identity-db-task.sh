# DEV Identity DB V4~V6 one-shot task (RPL-548). Runs as one stage per container: sh -c "<this file>" with IDENTITY_STAGE.
# Stages (the task definition in identity-db-task.tf chains them):
#   check : one container. Read-only verdict for IDENTITY_EXPECTED_VERSION (3..6). VERDICT=PASS only if it passes.
#   pre   : migrate step 1 (psql image). Verdict for 3..5, runtime-vs-owner check, fetch V1..V6 from the pinned commit into the
#           shared work volume and check each sha256. Writes nothing else into the work volume. Prints no VERDICT=PASS.
#   post  : migrate step 3 (psql image, starts only after the Flyway container succeeded). Re-checks the files, then the
#           verdict for version 6. VERDICT=PASS is printed only here, and only when this stage passes.
# Between pre and post, the official Flyway container runs "migrate" with the same work volume mounted read-only.
# Inputs (environment, set by identity-db-task.tf; credentials come from ECS secrets, never from plain environment):
#   IDENTITY_STAGE, IDENTITY_EXPECTED_VERSION, IDENTITY_DB_USER, IDENTITY_DB_PASSWORD, IDENTITY_EXPECTED_OWNER (migrate
#   account), IDENTITY_RUNTIME_USER (app account), IDENTITY_MIGRATION_SHA (40-hex platform-services commit),
#   IDENTITY_MIGRATION_SHA256 ("V1__x.sql:<sha256>,..."), IDENTITY_RDS_CA_SHA256 (sha256 of the RDS CA bundle, required input),
#   IDENTITY_DB_WORKDIR (shared work volume; /tmp for check), IDENTITY_DB_SCRATCH (SQL scratch, /tmp; never the work volume),
#   PGHOST PGPORT PGDATABASE PGSSLMODE PGCONNECT_TIMEOUT PGOPTIONS RDS_CA_URL are set by the task definition.
#   IDENTITY_DB_RETRY_SLEEP (default 15) exists for the script tests only.
# What is printed: stage names, fixed labels, counts, versions, checksums, and "STOP: <reason>" lines.
# What is NOT printed by this script: the password and SQL row values. The host and the user names can still appear in
# psql or Flyway error and log lines (the database driver and Flyway print the connection target); do not paste such
# logs into a PR without masking them.
# Not done here: GRANT. A missing runtime privilege stops the run with "권한 부여 필요" (grant is an Owner decision).

WORK="${IDENTITY_DB_WORKDIR:-/tmp}"
SCRATCH="${IDENTITY_DB_SCRATCH:-/tmp}"
STAGE="${IDENTITY_STAGE:-}"
STATE=FAIL
FINAL=0
trap 'if [ "$STATE" != PASS ]; then echo "VERDICT=FAIL"; elif [ "$FINAL" = 1 ]; then echo "VERDICT=PASS"; fi' EXIT
set -eu

die() { echo "STOP: $*"; exit 1; }

# --- input checks (the task definition validates these too; the script fails closed on its own) ---
case "$STAGE" in check|pre|post) ;; *) die "stage must be check, pre or post" ;; esac
case "${IDENTITY_EXPECTED_VERSION:-}" in 3|4|5|6) ;; *) die "expected version must be 3..6" ;; esac
if [ "$STAGE" = pre ] && [ "$IDENTITY_EXPECTED_VERSION" = 6 ]; then
  die "migrate needs the version before the run (3..5); 6 means nothing to apply"
fi
if [ "$STAGE" = post ] && [ "$IDENTITY_EXPECTED_VERSION" != 6 ]; then
  die "post stage verifies version 6"
fi
[ -n "${IDENTITY_DB_USER:-}" ] || die "login account is missing"
[ -n "${IDENTITY_DB_PASSWORD:-}" ] || die "password is missing"
[ -n "${IDENTITY_EXPECTED_OWNER:-}" ] || die "migrate account is missing"
[ -n "${IDENTITY_RUNTIME_USER:-}" ] || die "runtime account is missing"
[ -n "${PGHOST:-}" ] || die "host is missing"
case "${IDENTITY_RDS_CA_SHA256:-}" in *[!0-9a-f]*|"") die "RDS CA sha256 must be a lowercase 64-hex input" ;; esac
[ "${#IDENTITY_RDS_CA_SHA256}" -eq 64 ] || die "RDS CA sha256 must be 64 hex characters"
# DEV: runtime and migrate accounts are the same account (confirmed). A different runtime account needs a grant decision
# first: pre stops before any change. Only the pre stage enforces it; check and post stay read-only.
if [ "$STAGE" = pre ] && [ "$IDENTITY_RUNTIME_USER" != "$IDENTITY_EXPECTED_OWNER" ]; then
  die "runtime account differs from the migrate account: grant decision needed before migrate (nothing changed)"
fi

for tool in psql wget sha256sum; do
  command -v "$tool" >/dev/null 2>&1 || die "required tool missing: $tool"
done
if [ "$STAGE" = pre ]; then
  case "$IDENTITY_MIGRATION_SHA" in *[!0-9a-f]*|"") die "migration commit must be a lowercase 40-hex SHA" ;; esac
  [ "${#IDENTITY_MIGRATION_SHA}" -eq 40 ] || die "migration commit must be 40 hex characters"
fi

# The password reaches psql through the environment only, never as an argument. The login input is dropped after export.
export PGUSER="$IDENTITY_DB_USER"
export PGPASSWORD="$IDENTITY_DB_PASSWORD"
unset IDENTITY_DB_PASSWORD

# --- RDS CA bundle: downloaded in check and pre (fail closed), read-only reuse in post. Always pinned by sha256. ---
CA="$WORK/rds-ca.pem"
if [ "$STAGE" != post ]; then
  wget -q -O "$CA" "$RDS_CA_URL" || die "RDS CA bundle download failed"
fi
[ -s "$CA" ] || die "RDS CA bundle is missing or empty"
ca_got="$(sha256sum "$CA" | cut -d' ' -f1)"
[ "$ca_got" = "$IDENTITY_RDS_CA_SHA256" ] || die "RDS CA bundle sha256 does not match the input (nothing changed)"
export PGSSLROOTCERT="$CA"

# --- one psql call. Only exit code 2 (no connection, Aurora waking up) is retried: 3 tries with a 60s connect timeout each.
# DEADLINE caps the retries of this one container at 900s. Any SQL error (exit 3) is final.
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
# The DO block raises when the state is not exactly "versions 1..E succeeded with the pinned checksums, objects match E,
# the migrate account owns or is a member of the owner role, no other session locks the target tables". From V6 on it also
# requires the runtime account's schema USAGE and each shared_signup privilege (SELECT, INSERT, UPDATE, DELETE) separately.
# Flyway checksums are the line-based CRC32 values pinned in platform-services HistoryProfile.canonicalIdentityMigrations.
cat > "$SCRATCH/identity-check.sql" <<'SQL'
\set ON_ERROR_STOP on
START TRANSACTION READ ONLY;
SET LOCAL lock_timeout = '3s';
SET LOCAL statement_timeout = '30s';
SELECT set_config('identity.expected_version', :'expected_version', true) AS set_expected_version;
SELECT set_config('identity.expected_owner', :'expected_owner', true) AS set_expected_owner;
SELECT set_config('identity.runtime_user', :'runtime_user', true) AS set_runtime_user;
SELECT version, success, checksum FROM identity.flyway_schema_history ORDER BY installed_rank DESC LIMIT 20;
SELECT count(*) FILTER (WHERE NOT success) AS flyway_failed_rows FROM identity.flyway_schema_history;
SELECT s.ord, s.label, count(a.st) AS count FROM (VALUES (1, 'ACTIVE'), (2, 'INACTIVE'), (3, 'SUSPENDED'), (4, 'WITHDRAWN'), (5, '기타')) AS s(ord, label) LEFT JOIN (SELECT CASE WHEN status IN ('ACTIVE', 'INACTIVE', 'SUSPENDED', 'WITHDRAWN') THEN status ELSE '기타' END AS st FROM identity.platform_accounts) AS a ON a.st = s.label GROUP BY s.ord, s.label ORDER BY s.ord;
SELECT conname, convalidated, pg_get_constraintdef(oid) AS definition FROM pg_constraint WHERE connamespace = 'identity'::regnamespace AND conname IN ('platform_accounts_status_check', 'platform_accounts_dev_ai_access_check');
SELECT CASE WHEN EXISTS (SELECT 1 FROM pg_attribute WHERE attrelid = 'identity.platform_accounts'::regclass AND attname = 'version' AND NOT attisdropped) THEN '있음' ELSE '없음' END AS version_column,
       CASE WHEN EXISTS (SELECT 1 FROM pg_attribute WHERE attrelid = 'identity.platform_accounts'::regclass AND attname = 'dev_ai_access' AND NOT attisdropped) THEN '있음' ELSE '없음' END AS dev_ai_access_column,
       CASE WHEN to_regclass('identity.shared_signup') IS NOT NULL THEN '있음' ELSE '없음' END AS shared_signup_table,
       CASE WHEN EXISTS (SELECT 1 FROM pg_tables t WHERE t.schemaname = 'identity' AND t.tablename = 'platform_accounts' AND (t.tableowner = current_setting('identity.expected_owner') OR CASE WHEN EXISTS (SELECT 1 FROM pg_roles r WHERE r.rolname = current_setting('identity.expected_owner')) THEN pg_has_role(current_setting('identity.expected_owner'), t.tableowner, 'USAGE') ELSE false END)) THEN '소유자 또는 구성원' ELSE '해당 없음' END AS migrate_account_role;
SELECT count(*) FILTER (WHERE xact_start IS NOT NULL AND now() - xact_start > interval '60 seconds') AS open_transactions_over_60s FROM pg_stat_activity WHERE pid IS DISTINCT FROM pg_backend_pid() AND datname = current_database();
SELECT count(*) AS other_session_locks_on_target_tables FROM pg_locks WHERE locktype = 'relation' AND database = (SELECT d.oid FROM pg_database d WHERE d.datname = current_database()) AND pid IS DISTINCT FROM pg_backend_pid() AND relation IN (SELECT c.oid FROM pg_class c WHERE c.relnamespace = 'identity'::regnamespace AND c.relname IN ('platform_accounts', 'shared_signup'));
DO $verdict$
DECLARE
  e int := current_setting('identity.expected_version')::int;
  owner_name text := current_setting('identity.expected_owner');
  rt text := current_setting('identity.runtime_user');
  fails text := '';
  n int;
BEGIN
  IF EXISTS (SELECT 1 FROM identity.flyway_schema_history WHERE NOT success) THEN fails := fails || ' failed-history-row;'; END IF;
  IF EXISTS (SELECT 1 FROM identity.flyway_schema_history WHERE version ~ '^[0-9]+$' AND version::int > e) THEN fails := fails || ' history-above-expected;'; END IF;
  SELECT count(DISTINCT version::int) INTO n FROM identity.flyway_schema_history WHERE success AND version ~ '^[1-9][0-9]*$' AND version::int BETWEEN 1 AND e;
  IF n <> e THEN fails := fails || ' versions-1-to-expected-not-all-success;'; END IF;
  -- Pinned Flyway checksums (HistoryProfile.canonicalIdentityMigrations). Each success row 1..6 must carry its value.
  IF EXISTS (
    SELECT 1 FROM identity.flyway_schema_history h
    JOIN (VALUES (1, -1454289175), (2, 1506915702), (3, 1006919839), (4, -388694971), (5, 855838378), (6, 2019566057)) AS p(ver, crc) ON h.version = p.ver::text
    WHERE h.success AND h.checksum IS DISTINCT FROM p.crc AND p.ver <= e
  ) THEN fails := fails || ' checksum-mismatch;'; END IF;
  IF EXISTS (SELECT 1 FROM pg_attribute WHERE attrelid = 'identity.platform_accounts'::regclass AND attname = 'version' AND NOT attisdropped) IS DISTINCT FROM (e >= 4) THEN fails := fails || ' version-column-mismatch;'; END IF;
  IF EXISTS (SELECT 1 FROM pg_attribute WHERE attrelid = 'identity.platform_accounts'::regclass AND attname = 'dev_ai_access' AND NOT attisdropped) IS DISTINCT FROM (e >= 5) THEN fails := fails || ' dev-ai-access-column-mismatch;'; END IF;
  IF EXISTS (SELECT 1 FROM pg_constraint WHERE connamespace = 'identity'::regnamespace AND conname = 'platform_accounts_dev_ai_access_check') IS DISTINCT FROM (e >= 5) THEN fails := fails || ' dev-ai-access-check-mismatch;'; END IF;
  IF (to_regclass('identity.shared_signup') IS NOT NULL) IS DISTINCT FROM (e >= 6) THEN fails := fails || ' shared-signup-table-mismatch;'; END IF;
  IF (to_regproc('identity.shared_signup_guard_update') IS NOT NULL) IS DISTINCT FROM (e >= 6) THEN fails := fails || ' shared-signup-function-mismatch;'; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE connamespace = 'identity'::regnamespace AND conname = 'platform_accounts_status_check') THEN fails := fails || ' status-check-missing;'; END IF;
  IF EXISTS (SELECT 1 FROM pg_constraint WHERE connamespace = 'identity'::regnamespace AND conname = 'platform_accounts_status_check' AND pg_get_constraintdef(oid) LIKE '%WITHDRAWN%') IS DISTINCT FROM (e >= 4) THEN fails := fails || ' status-check-version-mismatch;'; END IF;
  IF EXISTS (SELECT 1 FROM pg_constraint WHERE connamespace = 'identity'::regnamespace AND conname IN ('platform_accounts_status_check', 'platform_accounts_dev_ai_access_check') AND NOT convalidated) THEN fails := fails || ' constraint-not-validated;'; END IF;
  IF EXISTS (SELECT 1 FROM identity.platform_accounts WHERE status NOT IN ('ACTIVE', 'INACTIVE', 'SUSPENDED', 'WITHDRAWN')) THEN fails := fails || ' status-outside-allowed-values;'; END IF;
  -- The migrate account must own platform_accounts or be a member of its owner role.
  IF NOT EXISTS (
    SELECT 1 FROM pg_tables t
    WHERE t.schemaname = 'identity' AND t.tablename = 'platform_accounts'
      AND (t.tableowner = owner_name OR CASE WHEN EXISTS (SELECT 1 FROM pg_roles r WHERE r.rolname = owner_name) THEN pg_has_role(owner_name, t.tableowner, 'USAGE') ELSE false END)
  ) THEN fails := fails || ' migrate-account-not-owner-or-member;'; END IF;
  -- Any other session holding or waiting for a lock on the target tables (pg_locks shows it even when pg_stat_activity hides the session).
  IF EXISTS (SELECT 1 FROM pg_locks WHERE locktype = 'relation' AND database = (SELECT d.oid FROM pg_database d WHERE d.datname = current_database()) AND pid IS DISTINCT FROM pg_backend_pid() AND relation IN (SELECT c.oid FROM pg_class c WHERE c.relnamespace = 'identity'::regnamespace AND c.relname IN ('platform_accounts', 'shared_signup'))) THEN fails := fails || ' target-table-locked-by-other-session;'; END IF;
  IF EXISTS (SELECT 1 FROM pg_stat_activity WHERE xact_start IS NOT NULL AND now() - xact_start > interval '60 seconds' AND pid IS DISTINCT FROM pg_backend_pid() AND datname = current_database()) THEN fails := fails || ' long-transaction;'; END IF;
  -- From V6: runtime account privileges, each checked on its own (has_table_privilege with a comma list is true if any one holds).
  IF e >= 6 THEN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = rt) THEN
      fails := fails || ' 권한 부여 필요: runtime account missing;';
    ELSE
      IF NOT has_schema_privilege(rt, 'identity', 'USAGE') THEN fails := fails || ' 권한 부여 필요: schema identity USAGE;'; END IF;
      IF NOT (CASE WHEN to_regclass('identity.flyway_schema_history') IS NULL THEN false ELSE has_table_privilege(rt, 'identity.flyway_schema_history', 'SELECT') END) THEN fails := fails || ' 권한 부여 필요: flyway history SELECT;'; END IF;
      IF NOT (CASE WHEN to_regclass('identity.shared_signup') IS NULL THEN false ELSE has_table_privilege(rt, 'identity.shared_signup', 'SELECT') END) THEN fails := fails || ' 권한 부여 필요: shared_signup SELECT;'; END IF;
      IF NOT (CASE WHEN to_regclass('identity.shared_signup') IS NULL THEN false ELSE has_table_privilege(rt, 'identity.shared_signup', 'INSERT') END) THEN fails := fails || ' 권한 부여 필요: shared_signup INSERT;'; END IF;
      IF NOT (CASE WHEN to_regclass('identity.shared_signup') IS NULL THEN false ELSE has_table_privilege(rt, 'identity.shared_signup', 'UPDATE') END) THEN fails := fails || ' 권한 부여 필요: shared_signup UPDATE;'; END IF;
      IF NOT (CASE WHEN to_regclass('identity.shared_signup') IS NULL THEN false ELSE has_table_privilege(rt, 'identity.shared_signup', 'DELETE') END) THEN fails := fails || ' 권한 부여 필요: shared_signup DELETE;'; END IF;
    END IF;
  END IF;
  -- Same conditions as IdentityLegacySchemaGuard (platform-services, adapter/persistence): no identity table in public,
  -- and no legacy identity history signature in public.flyway_schema_history. The guard blocks Flyway for these; the CLI
  -- path skips the guard, so the check must block them here. A missing public history table is not a legacy state.
  IF EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace ns ON ns.oid = c.relnamespace
             WHERE ns.nspname = 'public' AND c.relkind IN ('r', 'p')
               AND c.relname IN ('platform_accounts', 'password_credentials', 'external_identities', 'refresh_token', 'product_clients', 'carelog_registration_operation', 'shared_signup')) THEN
    fails := fails || ' legacy-public-identity-table;';
  END IF;
  -- Nested so the public query is planned only when the table exists (an unreadable table still errors: fail closed).
  IF EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace ns ON ns.oid = c.relnamespace WHERE ns.nspname = 'public' AND c.relname = 'flyway_schema_history' AND c.relkind IN ('r','p','v','m','f')) THEN
    IF EXISTS (
      SELECT 1 FROM public.flyway_schema_history h
      WHERE (h.version = '1' AND lower(trim(h.description)) = 'identity schema')
         OR (h.version = '2' AND lower(trim(h.description)) = 'refresh session single account')
    ) THEN fails := fails || ' legacy-public-identity-history;'; END IF;
  END IF;
  IF fails <> '' THEN RAISE EXCEPTION 'verdict: expected version % not met:%', e, fails; END IF;
END
$verdict$;
COMMIT;
SQL

verdict_check() {
  # $1 = expected version. A non-zero psql exit (including the DO block raise) fails the stage.
  run_psql -f "$SCRATCH/identity-check.sql" -v expected_version="$1" -v expected_owner="$IDENTITY_EXPECTED_OWNER" -v runtime_user="$IDENTITY_RUNTIME_USER"
}

# Checks each file of the set against the pinned sha256 values. Any mismatch, missing file or wrong count stops the stage.
verify_migration_files() {
  dir="$1"
  list="$SCRATCH/identity-migration-list.txt"
  printf '%s\n' "$IDENTITY_MIGRATION_SHA256" | tr ',' '\n' > "$list"
  count=0
  while IFS=: read -r name want; do
    case "$name" in V[1-6]__*.sql) ;; *) die "unexpected migration name" ;; esac
    case "$name" in */*) die "unexpected migration path" ;; esac
    case "$want" in *[!0-9a-f]*|"") die "sha256 must be lowercase hex" ;; esac
    [ "${#want}" -eq 64 ] || die "sha256 must be 64 hex characters"
    [ -s "$dir/$name" ] || die "migration file missing: $name"
    got="$(sha256sum "$dir/$name" | cut -d' ' -f1)"
    [ "$got" = "$want" ] || die "migration file sha256 mismatch (nothing applied)"
    count=$((count + 1))
  done < "$list"
  [ "$count" -eq 6 ] || die "exactly six migration files are required"
}

# pre only: fetch the exact V1..V6 files from the pinned commit into the work volume, then verify them.
download_migration_files() {
  dir="$WORK/migrations"
  rm -rf "$dir"
  mkdir -p "$dir"
  list="$SCRATCH/identity-migration-list.txt"
  printf '%s\n' "$IDENTITY_MIGRATION_SHA256" | tr ',' '\n' > "$list"
  while IFS=: read -r name want; do
    case "$name" in V[1-6]__*.sql) ;; *) die "unexpected migration name" ;; esac
    case "$name" in */*) die "unexpected migration path" ;; esac
    wget -q -O "$dir/$name" "https://raw.githubusercontent.com/ranikun-labs/platform-services/$IDENTITY_MIGRATION_SHA/platform-core/identity/src/main/resources/db/migration/$name" || die "migration file download failed"
  done < "$list"
  verify_migration_files "$dir"
}

case "$STAGE" in
  check)
    echo "STEP stage=check expected_version=$IDENTITY_EXPECTED_VERSION schema=identity"
    verdict_check "$IDENTITY_EXPECTED_VERSION" || die "read-only verdict did not match the expected version (no change made; see the psql message above)"
    echo "STEP check passed"
    STATE=PASS
    FINAL=1
    ;;
  pre)
    echo "STEP stage=pre expected_version=$IDENTITY_EXPECTED_VERSION schema=identity"
    verdict_check "$IDENTITY_EXPECTED_VERSION" || die "read-only verdict did not match the expected version (no change made; see the psql message above)"
    download_migration_files
    echo "STEP stage=pre passed: migration files verified count=6 commit=$IDENTITY_MIGRATION_SHA"
    STATE=PASS
    FINAL=0
    ;;
  post)
    # Runs only after the Flyway container succeeded (dependsOn SUCCESS). The work volume is mounted read-only here.
    verify_migration_files "$WORK/migrations"
    echo "STEP stage=post: migration files re-verified count=6"
    verdict_check 6 || die "post-apply verdict failed (versions, objects, or 권한 부여 필요 must be reviewed; nothing is retried)"
    echo "STEP stage=post passed: versions 1..6"
    STATE=PASS
    FINAL=1
    ;;
esac
exit 0
