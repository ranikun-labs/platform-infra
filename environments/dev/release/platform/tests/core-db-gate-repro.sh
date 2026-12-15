#!/usr/bin/env bash
# Reproduces the Core DB read-only gate against a real PostgreSQL 16 (throwaway cluster, no AWS, no CI job).
# It takes the exact session SQL from ../core-db-readonly-check.tf and substitutes each scenario's user name,
# so the only thing that can fail a scenario is the privilege check under test.
# Usage: bash tests/core-db-gate-repro.sh   (run as any user; re-execs as the postgres OS user when run as root)
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
TF_FILE="${TF_FILE:-$HERE/../core-db-readonly-check.tf}"

if [ -z "${PG_BIN:-}" ]; then
  if [ -x /usr/lib/postgresql/16/bin/postgres ]; then PG_BIN=/usr/lib/postgresql/16/bin; else PG_BIN="$(dirname "$(command -v pg_ctl)")"; fi
fi
if [ "$(id -u)" = "0" ]; then
  # The postgres OS user cannot read root-owned checkouts: copy the Terraform file to a world-readable scratch dir.
  SCRATCH="$(mktemp -d)"; chmod 755 "$SCRATCH"
  cp "$TF_FILE" "$SCRATCH/core-db-readonly-check.tf"; chmod 644 "$SCRATCH/core-db-readonly-check.tf"
  set +e
  runuser -u postgres -- env PG_BIN="$PG_BIN" TF_FILE="$SCRATCH/core-db-readonly-check.tf" bash "$0" "$@"
  rc=$?
  rm -rf "$SCRATCH"
  exit "$rc"
fi

WORK="$(mktemp -d)"
PORT=$((55000 + RANDOM % 1000))
cleanup() { "$PG_BIN/pg_ctl" -D "$WORK/data" -m immediate stop >/dev/null 2>&1 || true; rm -rf "$WORK"; }
trap cleanup EXIT

# Extract the session SQL template from the Terraform locals; keep the placeholder for the expected user.
python3 -I - "$TF_FILE" "$WORK/session_template.sql" <<'PY'
import sys
src, out = sys.argv[1], sys.argv[2]
line = next(l for l in open(src) if l.startswith('  core_check_session_sql = "'))
body = line.split('= "', 1)[1].rstrip("\n")
assert body.endswith('"'), "unexpected HCL string end"
body = body[:-1]
marker = "${var.core_db_readonly_check.expected_db_user}"
assert body.count(marker) == 1, "expected exactly one expected-user interpolation"
open(out, "w").write(body.replace(marker, "__EXPECTED__"))
PY

"$PG_BIN/initdb" -D "$WORK/data" -U postgres --auth=trust -E UTF8 >/dev/null
"$PG_BIN/pg_ctl" -D "$WORK/data" -o "-p $PORT -k $WORK" -l "$WORK/server.log" -w start >/dev/null

cat > "$WORK/setup.sql" <<'SQL'
CREATE ROLE owner_role NOLOGIN;
CREATE ROLE writer_role NOLOGIN;
CREATE ROLE rds_superuser NOLOGIN;
CREATE ROLE core_readonly LOGIN NOINHERIT;
CREATE ROLE col_writer LOGIN;
CREATE ROLE owner_member LOGIN;
CREATE ROLE set_writer LOGIN NOINHERIT;
CREATE ROLE super_member LOGIN;
CREATE ROLE predef_member LOGIN NOINHERIT;
CREATE ROLE tbl_owner LOGIN;
GRANT owner_role TO owner_member;
GRANT writer_role TO set_writer;
GRANT rds_superuser TO super_member;
GRANT pg_write_all_data TO predef_member WITH INHERIT FALSE, SET TRUE;
CREATE DATABASE platform;
\c platform
CREATE SCHEMA identity AUTHORIZATION owner_role;
SET ROLE owner_role;
CREATE TABLE identity.flyway_schema_history (installed_rank int, version text, success boolean, checksum int);
CREATE TABLE identity.platform_accounts (id int, name text);
INSERT INTO identity.flyway_schema_history VALUES (1, '1', true, 42);
INSERT INTO identity.platform_accounts VALUES (1, 'x');
RESET ROLE;
GRANT USAGE, CREATE ON SCHEMA identity TO tbl_owner;
SET ROLE tbl_owner;
CREATE TABLE identity.owned_tbl (id int);
REVOKE ALL ON identity.owned_tbl FROM tbl_owner;
RESET ROLE;
REVOKE CREATE ON SCHEMA identity FROM tbl_owner;
GRANT USAGE ON SCHEMA identity TO core_readonly, col_writer, owner_member, set_writer, super_member, predef_member, tbl_owner;
GRANT SELECT ON identity.flyway_schema_history, identity.platform_accounts TO core_readonly, col_writer, owner_member, set_writer, super_member, predef_member;
GRANT INSERT (name) ON identity.platform_accounts TO col_writer;
GRANT INSERT ON identity.platform_accounts TO writer_role;
SQL
"$PG_BIN/psql" -X -q -v ON_ERROR_STOP=1 -h "$WORK" -p "$PORT" -U postgres -d postgres -f "$WORK/setup.sql" >/dev/null

FAILS=0
run_case() {
  # $1 = label, $2 = session user, $3 = expected user name embedded in the SQL, $4 = fail|pass, $5 = expected gate message (fail only)
  local label="$1" user="$2" expected="$3" want="$4" wantmsg="${5:-}" sql out rc
  sql="$(python3 -I -c 'import sys; print(open(sys.argv[1]).read().replace("__EXPECTED__", sys.argv[2]), end="")' "$WORK/session_template.sql" "$expected")"
  set +e
  out="$("$PG_BIN/psql" -X -q -v ON_ERROR_STOP=1 -h "$WORK" -p "$PORT" -U "$user" -d platform -c "$sql" 2>&1)"
  rc=$?
  set -e
  local got gate_msg="" ok=0
  if [ "$rc" -ne 0 ]; then got=fail; gate_msg="$(printf '%s\n' "$out" | grep -o 'gate: [^"]*' | head -1 || true)"; else got=pass; fi
  if [ "$want" = "pass" ]; then
    if [ "$got" = "pass" ] && printf '%s\n' "$out" | grep -q platform_accounts_count; then ok=1; fi
  else
    if [ "$got" = "fail" ] && ! printf '%s\n' "$out" | grep -q platform_accounts_count && [ -n "$wantmsg" ] && printf '%s\n' "$out" | grep -qF "gate: $wantmsg"; then ok=1; fi
  fi
  [ "$ok" = "1" ] || FAILS=$((FAILS + 1))
  printf '%-34s user=%-13s want=%-4s got=%-4s rc=%s %s %s\n' "$label" "$user" "$want" "$got" "$rc" \
    "$([ "$ok" = "1" ] && echo OK || echo MISMATCH)" "${gate_msg:+[$gate_msg]}"
}

run_case "a column INSERT only"        col_writer   col_writer   fail "direct write privilege on an identity table or column"
run_case "b member of owner role"      owner_member owner_member fail "session user has role membership"
run_case "c NOINHERIT, SET to writer"  set_writer   set_writer   fail "session user has role membership"
run_case "e member of rds_superuser"   super_member  super_member fail "session user has role membership"
run_case "g pg_write_all_data NOINH+SET" predef_member  predef_member    fail "session user has role membership"
run_case "h owner revoked own privileges" tbl_owner   tbl_owner     fail "session user owns an identity table"
run_case "d normal read-only user"     core_readonly core_readonly pass
run_case "f control: name mismatch"    core_readonly other_user   fail "session user is not the expected read-only user"

echo "mismatches: $FAILS"
[ "$FAILS" -eq 0 ]
