#!/usr/bin/env bash
# Runs the read-only verdict SQL of identity-db-task.sh against a throwaway PostgreSQL 16 on 127.0.0.1 (RPL-548).
# Not the DEV database: a temporary cluster with trust auth, removed at the end. The V1..V6 files come from the
# platform-services commit PS_REF (default origin/dev) via git show and are written only to a temp directory.
# Each scenario builds the state it names from the real files, then runs the check as the read-only account.
# Account names here are test-only placeholders.
# Usage: PS_REPO=/path/to/platform-services bash tests/identity-check-pg.sh
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="${SCRIPT:-$HERE/../identity-db-task.sh}"
PS_REPO="${PS_REPO:?set PS_REPO to a platform-services checkout}"
PS_REF="${PS_REF:-origin/dev}"
PG_BIN="${PG_BIN:-/usr/lib/postgresql/16/bin}"
MIG_PATH="platform-core/identity/src/main/resources/db/migration"
NAMES="V1__identity_schema.sql V2__refresh_session_single_account.sql V3__carelog_registration_operation.sql V4__account_status_lifecycle.sql V5__dev_ai_access_eligibility.sql V6__shared_signup.sql"
CRCS="-1454289175 1506915702 1006919839 -388694971 855838378 2019566057"

SCR="$(mktemp -d)"
chmod 755 "$SCR"
PORT=$((56000 + $$ % 1000))

if [ "$(id -u)" = "0" ]; then
  # PostgreSQL refuses to run as root: copy inputs to the temp directory and re-run as the postgres OS user.
  mkdir -p "$SCR/mig"; chmod 755 "$SCR/mig"
  cp "$SCRIPT" "$SCR/identity-db-task.sh"; chmod 644 "$SCR/identity-db-task.sh"
  for n in $NAMES; do git -C "$PS_REPO" show "$PS_REF:$MIG_PATH/$n" > "$SCR/mig/$n"; done
  chmod 644 "$SCR/mig/"*
  cp "$0" "$SCR/identity-check-pg.sh"; chmod 755 "$SCR/identity-check-pg.sh"
  chown postgres "$SCR"
  runuser -u postgres -- env PG_BIN="$PG_BIN" PORT="$PORT" SCR_IN="$SCR" bash "$SCR/identity-check-pg.sh"
  rc=$?
  rm -rf "$SCR"
  exit "$rc"
fi

WORK="${SCR_IN:?internal: run through the root wrapper}"
MIG="$WORK/mig"
P="$(command -v psql)"
"$PG_BIN/initdb" -D "$WORK/data" -U postgres --auth=trust >/dev/null 2>&1 || { echo "initdb failed"; exit 1; }
"$PG_BIN/pg_ctl" -D "$WORK/data" -o "-p $PORT -k $WORK -c listen_addresses=127.0.0.1" -l "$WORK/pg.log" -w start >/dev/null 2>&1 || { echo "pg start failed"; exit 1; }
cleanup() { "$PG_BIN/pg_ctl" -D "$WORK/data" -m immediate stop >/dev/null 2>&1 || true; }
trap cleanup EXIT

# The check SQL is extracted from the real script, so the test runs exactly what the task runs.
awk '/identity-check.sql" <<.SQL.$/{f=1; next} /^SQL$/{f=0} f' "$WORK/identity-db-task.sh" > "$WORK/check.sql"
grep -q 'START TRANSACTION READ ONLY' "$WORK/check.sql" || { echo "could not extract the check SQL"; exit 1; }

su_sql() { "$P" -X -q -v ON_ERROR_STOP=1 -h 127.0.0.1 -p "$PORT" -U postgres -d "$1" -c "$2" >"$WORK/su.out" 2>&1 || { [ -n "${PG_TEST_DEBUG:-}" ] && head -2 "$WORK/su.out" >&2; return 1; }; }

for r in identity_owner identity_runtime identity_readonly identity_member identity_other; do
  su_sql postgres "CREATE ROLE $r LOGIN" || { echo "role setup failed"; exit 1; }
done
su_sql postgres "GRANT identity_owner TO identity_member" || exit 1

# Build platform_t with the identity schema at V1..V<top> (real files) and a Flyway-shaped history of the same rows.
build_db() {
  top="$1"
  su_sql postgres "DROP DATABASE IF EXISTS platform_t" || true
  su_sql postgres "CREATE DATABASE platform_t OWNER identity_owner" || return 1
  su_sql platform_t "CREATE SCHEMA identity AUTHORIZATION identity_owner" || return 1
  su_sql platform_t "GRANT USAGE ON SCHEMA identity TO identity_readonly, identity_runtime" || return 1
  su_sql platform_t "CREATE TABLE identity.flyway_schema_history (installed_rank int PRIMARY KEY, version varchar(50), description varchar(200), type varchar(20), script varchar(1000), checksum int, installed_by varchar(100), installed_on timestamp DEFAULT now(), execution_time int, success boolean)" || return 1
  su_sql platform_t "ALTER TABLE identity.flyway_schema_history OWNER TO identity_owner" || return 1
  v=1; rank=0
  for n in $NAMES; do
    [ "$v" -le "$top" ] || break
    crc=$(echo $CRCS | cut -d' ' -f"$v")
    rank=$((rank + 1))
    printf 'SET ROLE identity_owner;\nSET search_path = identity;\n\\i %s\n' "$MIG/$n" > "$WORK/load.sql"
    "$P" -X -q -v ON_ERROR_STOP=1 -h 127.0.0.1 -p "$PORT" -U postgres -d platform_t -f "$WORK/load.sql" >"$WORK/load.out" 2>&1 || { cat "$WORK/load.out" | head -3; return 1; }
    su_sql platform_t "INSERT INTO identity.flyway_schema_history (installed_rank, version, description, type, script, checksum, installed_by, execution_time, success) VALUES ($rank, '$v', '$n', 'SQL', '$n', $crc, 'identity_owner', 1, true)" || return 1
    v=$((v + 1))
  done
  su_sql platform_t "GRANT SELECT ON ALL TABLES IN SCHEMA identity TO identity_readonly, identity_runtime" || return 1
  return 0
}

# Runtime grants a real apply needs from V6 on (the Owner's grant decision is simulated here, nothing else).
grant_runtime() {
  su_sql platform_t "GRANT SELECT, INSERT, UPDATE, DELETE ON identity.shared_signup TO identity_runtime"
}

verdict() {  # verdict <expected_version> <expected_owner> <runtime_user>; sets rc and writes out.txt
  PGOPTIONS="-c search_path=pg_catalog -c lock_timeout=3s -c default_transaction_read_only=on" "$P" -X -q -v ON_ERROR_STOP=1 -h 127.0.0.1 -p "$PORT" -U identity_readonly -d platform_t \
    -v expected_version="$1" -v expected_owner="$2" -v runtime_user="$3" -f "$WORK/check.sql" >"$WORK/out.txt" 2>&1
  rc=$?
  if [ -n "${PG_TEST_DEBUG:-}" ] && [ "$rc" != 0 ]; then grep -m3 -E "ERROR|verdict|LINE" "$WORK/out.txt" >&2; fi
}

RESULTS=0; FAILS=0; rc=125  # 125 = setup failed before the verdict ran (counts as a failure)
expect_rc() {  # expect_rc <label> <pass|reject> <needle or empty>
  label="$1"; want="$2"; needle="$3"
  RESULTS=$((RESULTS + 1))
  bad=0
  if [ "$want" = pass ] && [ "$rc" != 0 ]; then bad=1; fi
  if [ "$want" = reject ] && [ "$rc" = 0 ]; then bad=1; fi
  if [ -n "$needle" ] && ! grep -qF -- "$needle" "$WORK/out.txt"; then bad=1; fi
  if [ "$bad" = 0 ]; then echo "ok   $label (rc=$rc)"; else echo "FAIL $label (rc=$rc)"; FAILS=$((FAILS + 1)); fi
}

# 1. V1..V3, expected 3: pass.
build_db 3 && verdict 3 identity_owner identity_runtime; expect_rc "V3 state, expected 3 passes" pass ""
# 2. V1..V6 with runtime grants, expected 6: pass.
build_db 6 && grant_runtime && verdict 6 identity_owner identity_runtime; expect_rc "V6 state with runtime grants, expected 6 passes" pass ""
# 3. V3 state, expected 6: reject.
build_db 3 && verdict 6 identity_owner identity_runtime; expect_rc "V3 state, expected 6 rejected" reject "versions-1-to-expected"
# 4. V6 state, expected 3: reject.
build_db 6 && verdict 3 identity_owner identity_runtime; expect_rc "V6 state, expected 3 rejected" reject ""
# 5. failed history row: reject.
build_db 3 && su_sql platform_t "INSERT INTO identity.flyway_schema_history (installed_rank, version, description, type, script, checksum, installed_by, execution_time, success) VALUES (9, '4', 'x', 'SQL', 'x', 0, 'identity_owner', 1, false)" && verdict 3 identity_owner identity_runtime; expect_rc "failed history row rejected" reject "failed-history-row"
# 6. checksum differs from the pinned value on V2: reject.
build_db 3 && su_sql platform_t "UPDATE identity.flyway_schema_history SET checksum = 12345 WHERE version = '2'" && verdict 3 identity_owner identity_runtime; expect_rc "checksum mismatch on V2 rejected" reject "checksum-mismatch"
# 7. migrate account neither owner nor member: reject.
build_db 3 && verdict 3 identity_other identity_runtime; expect_rc "migrate account not owner or member rejected" reject "migrate-account-not-owner-or-member"
# 8. migrate account is a member of the owner role: pass.
build_db 3 && verdict 3 identity_member identity_runtime; expect_rc "migrate account as member of owner passes" pass ""
# 9. status value outside the allowed list (CHECK dropped as drift): reject.
build_db 3 && su_sql platform_t "ALTER TABLE identity.platform_accounts DROP CONSTRAINT platform_accounts_status_check; INSERT INTO identity.platform_accounts (id, status, created_at, updated_at) VALUES (gen_random_uuid(), 'DELETED', now(), now())" && verdict 3 identity_owner identity_runtime; expect_rc "status value outside allowed list rejected" reject "status-outside-allowed-values"
# 10. runtime lacks shared_signup DELETE only: reject, and the message names DELETE.
build_db 6 && su_sql platform_t "GRANT SELECT, INSERT, UPDATE ON identity.shared_signup TO identity_runtime" && verdict 6 identity_owner identity_runtime; expect_rc "missing runtime DELETE on shared_signup rejected" reject "권한 부여 필요: shared_signup DELETE"
# 11. runtime lacks schema USAGE only: reject.
build_db 6 && grant_runtime && su_sql platform_t "REVOKE USAGE ON SCHEMA identity FROM identity_runtime" && verdict 6 identity_owner identity_runtime; expect_rc "missing runtime schema USAGE rejected" reject "권한 부여 필요: schema identity USAGE"
# 12. runtime lacks SELECT on the Flyway history table: reject.
build_db 6 && grant_runtime && su_sql platform_t "REVOKE SELECT ON identity.flyway_schema_history FROM identity_runtime" && verdict 6 identity_owner identity_runtime; expect_rc "missing runtime history SELECT rejected" reject "권한 부여 필요: flyway history SELECT"
# 13. same account as runtime (DEV case): pass at V6.
build_db 6 && verdict 6 identity_owner identity_owner; expect_rc "runtime equal to migrate account passes at V6" pass ""
# 14. another session holds a lock on platform_accounts: reject.
build_db 3 && { "$P" -X -q -h 127.0.0.1 -p "$PORT" -U identity_owner -d platform_t -c "BEGIN; LOCK TABLE identity.platform_accounts IN ACCESS SHARE MODE; SELECT pg_sleep(6); COMMIT;" >/dev/null 2>&1 & }; sleep 2; verdict 3 identity_owner identity_runtime; expect_rc "other session lock on platform_accounts rejected" reject "target-table-locked-by-other-session"; wait
# 15. legacy identity table in public (IdentityLegacySchemaGuard condition): reject.
build_db 3 && su_sql platform_t "CREATE TABLE public.platform_accounts (id int)" && verdict 3 identity_owner identity_runtime; expect_rc "legacy identity table in public rejected" reject "legacy-public-identity-table"
# 16. legacy history signature in public.flyway_schema_history: reject.
build_db 3 && su_sql platform_t "CREATE TABLE public.flyway_schema_history (version text, description text); INSERT INTO public.flyway_schema_history VALUES ('2', 'Refresh session single account'); GRANT SELECT ON public.flyway_schema_history TO identity_readonly" && verdict 3 identity_owner identity_runtime; expect_rc "legacy public history signature rejected" reject "legacy-public-identity-history"
# 17. public history exists but the check account cannot read it: reject (fail closed, never treated as absent).
build_db 3 && su_sql platform_t "CREATE TABLE public.flyway_schema_history (version text, description text)" && verdict 3 identity_owner identity_runtime; expect_rc "unreadable public history table rejected" reject "permission denied"

echo "RESULT scenarios=$RESULTS fail=$FAILS"
[ "$FAILS" = 0 ]
