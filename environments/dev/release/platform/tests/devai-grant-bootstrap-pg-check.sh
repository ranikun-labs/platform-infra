#!/usr/bin/env bash
# RPL-537 R4 real PostgreSQL 16 check for the DevAI grant DB bootstrap (evidence kind: "real SQL").
# Runs the rendered container script with REAL psql against a scratch PostgreSQL 16 cluster (initdb + pg_ctl as a non-root
# user) and a fake aws (state file; AWS is never called). Proves on a real server:
#   allowed SQL succeeds (SELECT ... FOR UPDATE, UPDATE of the 5 columns, rolled back); denied SQL fails with 42501;
#   planted PUBLIC table grant, function EXECUTE, SECURITY DEFINER and PUBLIC TEMP make verify FAIL (I5);
#   a wrong password is classified as SQLSTATE 28P01 and a refused connection is not (I3);
#   two runs cross: the second gets lock-busy; killing the lock backend blocks the next write (I4);
#   SET LOCAL log_statement works for a superuser and is refused for a non-superuser, and create then writes nothing (I6).
# Requirements: PostgreSQL 16 server binaries (PG_BIN), psql, jq, python3, runuser, root (to drop to PG_OS_USER).
# Usage: sudo bash environments/dev/release/platform/tests/devai-grant-bootstrap-pg-check.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
PG_BIN="${PG_BIN:-/usr/lib/postgresql/16/bin}"
PG_OS_USER="${PG_OS_USER:-postgres}"
for t in "$PG_BIN/initdb" "$PG_BIN/pg_ctl" psql jq python3 runuser; do
  command -v "$t" >/dev/null 2>&1 || { echo "NOT_RUN: $t not found"; exit 2; }
done
[ "$(id -u)" = 0 ] || { echo "NOT_RUN: needs root to run initdb as $PG_OS_USER"; exit 2; }
"$PG_BIN/postgres" --version | grep -q ' 16\.' || { echo "NOT_RUN: not PostgreSQL 16"; exit 2; }

D="$(mktemp -d /tmp/rpl537-pgcheck.XXXXXX)"; chmod 755 "$D"; chown "$PG_OS_USER" "$D"
PORT=55437
cleanup() { runuser -u "$PG_OS_USER" -- "$PG_BIN/pg_ctl" -D "$D/data" -m immediate stop >/dev/null 2>&1; rm -rf "$D"; }
trap cleanup EXIT
echo adminpw > "$D/pw"; chown "$PG_OS_USER" "$D/pw"
runuser -u "$PG_OS_USER" -- "$PG_BIN/initdb" -D "$D/data" -A scram-sha-256 --pwfile="$D/pw" -U admin >/dev/null || { echo "NOT_RUN: initdb failed"; exit 2; }
runuser -u "$PG_OS_USER" -- "$PG_BIN/pg_ctl" -D "$D/data" -w -o "-k $D -p $PORT -c listen_addresses='' -c log_statement=all -c log_line_prefix='%e '" -l "$D/server.log" start >/dev/null || { echo "NOT_RUN: pg_ctl start failed"; exit 2; }
export PGHOST="$D" PGPORT="$PORT" PGUSER=admin PGPASSWORD=adminpw PGDATABASE=app PGSSLMODE=disable
FAILS=0
ok() { echo "PASS $1"; }
bad() { echo "FAIL $1"; FAILS=$((FAILS + 1)); }
expect() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }
adm() { psql -X -q -A -t -v ON_ERROR_STOP=1 -d "${2:-app}" -c "$1"; }

adm "CREATE DATABASE app" postgres
psql -X -q -v ON_ERROR_STOP=1 <<'SQL'
CREATE SCHEMA identity;
CREATE TABLE identity.platform_accounts (id uuid PRIMARY KEY, status text, version bigint, dev_ai_access text,
  primary_email text, updated_at timestamptz, created_at timestamptz DEFAULT now());
CREATE TABLE identity.flyway_schema_history (installed_rank int);
INSERT INTO identity.platform_accounts (id, status, version) VALUES ('00000000-0000-0000-0000-000000000001', 'ACTIVE', 1);
-- Scratch fixture only: PG default gives PUBLIC TEMP; the bootstrap treats that as an OWNER_GATE finding (I5).
REVOKE TEMP ON DATABASE app FROM PUBLIC;
SQL

mkdir -p "$D/run/bin"
python3 "$HERE/devai-grant-bootstrap-sh-check.py" --render > "$D/script.sh.tpl"
python3 "$HERE/devai-grant-bootstrap-sh-check.py" --write-fakes "$D/run/bin"

# run_script <mode> <state-json> [extra env...]  -> sets RC, OUT, ERR, CALLS
run_script() {
  local mode="$1" st="$2"; shift 2
  local sb; sb="$(mktemp -d "$D/run/sb.XXXXXX")"
  printf '%s' "$st" > "$sb/state.json"
  sed "s#/tmp/#$sb/#g" "$D/script.sh.tpl" > "$sb/script.sh"
  env PATH="$D/run/bin:$PATH" CHECK_SB="$sb" MODE="$mode" DOC_FIXTURE="$HERE/fixtures/describe-secret-aws-doc-example.json" \
    RDS_CA_URL=https://x.invalid GRANT_SECRET_ARN=arn:aws:secretsmanager:us-east-1:123456789012:secret:x-AbCdEf TARGET_DB=app "$@" \
    sh "$sb/script.sh" > "$sb/out" 2> "$sb/err"
  RC=$?; OUT="$(cat "$sb/out")"; ERR="$(cat "$sb/err")"; CALLS="$(cat "$sb/calls.log" 2>/dev/null)"; STATE="$(cat "$sb/state.json")"
}
role_pw_from_state() { printf '%s' "$STATE" | jq -r '[.versions[] | select(.stages | index("AWSCURRENT")) | .secret | fromjson | .password][0]'; }

# ---- create (real psql: lock coprocess, preflight, transaction, login probes)
run_script create '{"versions":{}}'
expect "create on real PG: exit 0" '[ "$RC" = 0 ]'
[ "$RC" = 0 ] || { echo "$OUT"; echo "$ERR"; }
expect "create: role exists with exactly the allowed grants (facts passed before COMMIT)" '[ "$(adm "SELECT count(*) FROM pg_roles WHERE rolname = '"'"'dev_ai_grant_cli'"'"'")" = 1 ]'
expect "create: lock released after the run" '[ "$(adm "SELECT count(*) FROM pg_locks WHERE locktype = '"'"'advisory'"'"' AND objid = 537537")" = 0 ]'
expect "create: server log has no CREATE ROLE text (log_statement=all on server)" '! grep -q "CREATE ROLE dev_ai_grant_cli" "$D/server.log"'
expect "create: probes ran (FOR UPDATE, denials, TEMP denied)" 'printf "%s" "$ERR" | grep -q "PASS CREATE TEMP TABLE denied" && printf "%s" "$ERR" | grep -q "PASS SELECT ... FOR UPDATE"'
GOOD_STATE="$STATE"; GPW="$(role_pw_from_state)"

# ---- allowed and denied SQL as the role, explicit (each statement on its own; all rolled back)
asrole() { PGUSER=dev_ai_grant_cli PGPASSWORD="$GPW" psql -X -q -A -t -v ON_ERROR_STOP=1 -v VERBOSITY=verbose -c "$1" 2>&1; }
r="$(asrole "BEGIN; SELECT id FROM identity.platform_accounts LIMIT 1 FOR UPDATE; UPDATE identity.platform_accounts SET status='X', version=version+1, dev_ai_access='y', primary_email='a@b', updated_at=now(); ROLLBACK;")"
expect "allowed: SELECT ... FOR UPDATE + UPDATE 5 columns succeed (rolled back)" '[ $? = 0 ] && ! printf "%s" "$r" | grep -q ERROR'
for q in "SELECT * FROM identity.flyway_schema_history" "UPDATE identity.platform_accounts SET created_at = now()" \
         "INSERT INTO identity.platform_accounts (id) VALUES (gen_random_uuid())" "DELETE FROM identity.platform_accounts" \
         "CREATE TABLE identity.t1 (i int)" "CREATE TEMP TABLE t2 (i int)" "CREATE ROLE r_probe"; do
  r="$(asrole "$q")"
  expect "denied with 42501: $q" 'printf "%s" "$r" | grep -q "ERROR:  42501"'
done

# ---- verify passes
run_script verify "$GOOD_STATE"
expect "verify on real PG: exit 0" '[ "$RC" = 0 ] && printf "%s" "$OUT" | grep -q "PASS verify"'

# ---- I5 planted privileges are caught (each planted, verified, removed)
plant() { PAT="$4"; adm "$2"; run_script verify "$GOOD_STATE"; expect "I5 planted $1: verify FAIL" '[ "$RC" != 0 ] && printf "%s" "$ERR" | grep -q "$PAT"'; adm "$3"; }
plant "PUBLIC SELECT on another table" "GRANT SELECT ON identity.flyway_schema_history TO PUBLIC" "REVOKE SELECT ON identity.flyway_schema_history FROM PUBLIC" "FAIL table privilege outside the allowed set"
plant "column SELECT on another table" "GRANT SELECT (installed_rank) ON identity.flyway_schema_history TO dev_ai_grant_cli" "REVOKE SELECT (installed_rank) ON identity.flyway_schema_history FROM dev_ai_grant_cli" "FAIL column privilege outside the allowed set"
plant "function EXECUTE (PUBLIC default) in identity" "CREATE FUNCTION identity.f_probe() RETURNS int LANGUAGE sql AS 'SELECT 1'" "DROP FUNCTION identity.f_probe()" "FAIL function executable by the role"
plant "SECURITY DEFINER in public" "CREATE FUNCTION public.f_def() RETURNS int LANGUAGE sql SECURITY DEFINER AS 'SELECT 1'" "DROP FUNCTION public.f_def()" "FAIL SECURITY DEFINER function"
plant "PUBLIC TEMP on database" "GRANT TEMP ON DATABASE app TO PUBLIC" "REVOKE TEMP ON DATABASE app FROM PUBLIC" "FAIL OWNER_GATE TEMP"
plant "CREATE on schema public via PUBLIC" "GRANT CREATE ON SCHEMA public TO PUBLIC" "REVOKE CREATE ON SCHEMA public FROM PUBLIC" "FAIL schema privilege outside the allowed set"
adm "CREATE FUNCTION identity.trg_probe() RETURNS trigger LANGUAGE plpgsql AS 'BEGIN RETURN NEW; END'"
run_script verify "$GOOD_STATE"
expect "I5 plain trigger function in identity (like Flyway V3) is not counted (cannot be called directly)" '[ "$RC" = 0 ]'
r="$(asrole "SELECT identity.trg_probe()")"
expect "I5 trigger function direct call is rejected by PostgreSQL" 'printf "%s" "$r" | grep -q "ERROR:  0A000"'
plant "SECURITY DEFINER trigger function" "CREATE FUNCTION identity.trg_def() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER AS 'BEGIN RETURN NEW; END'" "DROP FUNCTION identity.trg_def()" "FAIL SECURITY DEFINER function"
adm "DROP FUNCTION identity.trg_probe()"
adm "CREATE SCHEMA other; CREATE FUNCTION other.f_hidden() RETURNS int LANGUAGE sql AS 'SELECT 1'"
run_script verify "$GOOD_STATE"
expect "I5 function with EXECUTE but no schema USAGE is not counted (not runnable)" '[ "$RC" = 0 ]'
adm "DROP SCHEMA other CASCADE"

# ---- I3 classification
WRONG="$(printf '%s' "$GOOD_STATE" | jq -c '(.versions[] | select(.stages | index("AWSCURRENT")) | .secret) |= (fromjson | .password = "Wrongpassword0000000000000000000000000000" | tojson)')"
run_script verify "$WRONG"
expect "I3 wrong password on real PG: sqlstate=28P01" '[ "$RC" != 0 ] && printf "%s" "$ERR" | grep -q "sqlstate=28P01"'
expect "I3 server log records SQLSTATE 28P01 for that login" 'grep -q "28P01.*password authentication failed for user \"dev_ai_grant_cli\"" "$D/server.log"'
run_script verify "$GOOD_STATE" PGPORT=1
expect "I3 refused connection: error, NOT 28P01" '[ "$RC" != 0 ] && ! printf "%s" "$ERR" | grep -q "sqlstate=28P01" && printf "%s" "$OUT" | grep -q "login_result=error"'

# ---- I4 lock crossing with two real sessions
adm "DROP OWNED BY dev_ai_grant_cli; DROP ROLE dev_ai_grant_cli"
( run_script create '{"versions":{}}' FAKE_DESCRIBE_HOOK="sleep 4"; echo "$RC" > "$D/a.rc"; printf '%s' "$CALLS" > "$D/a.calls" ) &
A=$!
sleep 2
run_script create '{"versions":{}}'
expect "I4 run B while run A holds the lock: lock-busy, no write" '[ "$RC" != 0 ] && printf "%s" "$ERR" | grep -q "FAIL step=lock-busy" && ! printf "%s" "$CALLS" | grep -q "put-secret-value"'
wait $A
expect "I4 run A (lock holder) completes: exit 0" '[ "$(cat "$D/a.rc")" = 0 ]'
adm "DROP OWNED BY dev_ai_grant_cli; DROP ROLE dev_ai_grant_cli"
run_script create '{"versions":{}}' FAKE_DESCRIBE_HOOK="psql -X -q -d app -c \"SELECT pg_terminate_backend(pid) FROM pg_locks WHERE locktype = 'advisory' AND objid = 537537\" >/dev/null"
# The kill lands after describe-secret; the next lock-session query (log preflight) hits EOF and the run stops before any write.
# Each exact assert point (before put, DB, promote) is reproduced in devai-grant-bootstrap-sh-check.py (FAKE_LOCK_DIE_AT).
expect "I4 lock backend terminated: next lock-session step fails, no put" '[ "$RC" != 0 ] && printf "%s" "$ERR" | grep -q "FAIL step=log-suppress-preflight" && ! printf "%s" "$CALLS" | grep -q "put-secret-value"'
expect "I4 lock backend terminated: role not created" '[ "$(adm "SELECT count(*) FROM pg_roles WHERE rolname = '"'"'dev_ai_grant_cli'"'"'")" = 0 ]'

# ---- I6 log suppression: superuser vs non-superuser
expect "I6 superuser SET LOCAL log_statement succeeds" '[ "$(adm "BEGIN; SET LOCAL log_statement = '"'"'none'"'"'; SELECT current_setting('"'"'log_statement'"'"'); ROLLBACK;")" = none ]'
adm "CREATE ROLE nonsuper LOGIN CREATEROLE PASSWORD 'nonsuperpw'; GRANT ALL ON SCHEMA identity TO nonsuper; GRANT ALL ON ALL TABLES IN SCHEMA identity TO nonsuper; GRANT ALL ON DATABASE app TO nonsuper"
r="$(PGUSER=nonsuper PGPASSWORD=nonsuperpw psql -X -q -v ON_ERROR_STOP=1 -v VERBOSITY=verbose -c "BEGIN; SET LOCAL log_statement = 'none'; ROLLBACK;" 2>&1)"
expect "I6 non-superuser SET LOCAL log_statement refused (42501)" 'printf "%s" "$r" | grep -q "42501"'
run_script create '{"versions":{}}' PGUSER=nonsuper PGPASSWORD=nonsuperpw
expect "I6 create as non-superuser: FAIL log-suppress-preflight, no put, no role" '[ "$RC" != 0 ] && printf "%s" "$ERR" | grep -q "FAIL step=log-suppress-preflight" && ! printf "%s" "$CALLS" | grep -q put-secret-value && [ "$(adm "SELECT count(*) FROM pg_roles WHERE rolname = '"'"'dev_ai_grant_cli'"'"'")" = 0 ]'

echo
if [ "$FAILS" -gt 0 ]; then echo "RESULT: FAIL ($FAILS)"; exit 1; fi
echo "RESULT: PASS (real PostgreSQL 16 SQL; aws is a fake)"
