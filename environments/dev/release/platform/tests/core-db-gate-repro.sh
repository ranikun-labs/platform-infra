#!/usr/bin/env bash
# Reproduces the Core DB read-only gate and the read-only report against a real PostgreSQL 16 (throwaway cluster, no AWS, no CI job).
# It takes the exact session SQL from ../core-db-readonly-check.tf and substitutes each scenario's user name,
# so the only thing that can fail a scenario is the check under test.
# Schema states: "pre" = V1 only (before V4), "drift" = V1 without the status CHECK and with a value outside the allowed list,
# "post" = V1 + V4 + V5 + V6 (reduced mirror of the migrations in platform-services platform-core/identity).
# Usage: bash tests/core-db-gate-repro.sh   (run as any user; re-execs as the postgres OS user when run as root)
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
TF_FILE="${TF_FILE:-$HERE/../core-db-readonly-check.tf}"

# Static guard (RPL-548): in the wide scope every pg_locks and pg_stat_activity statement excludes only this backend with
# IS DISTINCT FROM, not <>, because <> drops rows whose pid is NULL (prepared transactions), which must still be counted.
# The narrow scope must not read sessions, locks or settings.
python3 -I - "$TF_FILE" <<'PY'
import re, sys
src = open(sys.argv[1], encoding="utf-8").read()
defs = {}
for l in src.splitlines():
    m = re.match(r'^  (core_check_(?:sql_\w+|session_sql_(?:narrow|wide)))\s+= "(.*)"$', l)
    if m:
        defs[m.group(1)] = m.group(2)
def resolve(name):
    def rep(m):
        ref = m.group(1)
        if ref == "var.core_db_readonly_check.expected_db_user":
            return "__EXPECTED__"
        if ref.startswith("local."):
            return resolve(ref[len("local."):])
        sys.exit("repro: unexpected interpolation " + ref)
    return re.sub(r"\$\{([^}]+)\}", rep, defs[name])
wide = resolve("core_check_session_sql_wide")
narrow = resolve("core_check_session_sql_narrow")
locks = [x for x in wide.split(";") if "FROM pg_locks" in x]
bad = [x for x in locks if "l.pid IS DISTINCT FROM pg_backend_pid()" not in x or re.search(r"pid\s*<>", x)]
if len(locks) != 2 or bad:
    sys.exit("repro: pg_locks statements must use 'l.pid IS DISTINCT FROM pg_backend_pid()' (statements=%d, bad=%d)" % (len(locks), len(bad)))
acts = [x for x in wide.split(";") if "FROM pg_stat_activity" in x]
bad_a = [x for x in acts if "s.pid IS DISTINCT FROM pg_backend_pid()" not in x or re.search(r"pid\s*<>", x)]
if len(acts) != 2 or bad_a:
    sys.exit("repro: pg_stat_activity statements must use 's.pid IS DISTINCT FROM pg_backend_pid()' (statements=%d, bad=%d)" % (len(acts), len(bad_a)))
for word in ("pg_locks", "pg_stat_activity", "SHOW ", "platform_accounts_count"):
    if word in narrow:
        sys.exit("repro: narrow scope must not contain " + word)
print("ok: wide self-exclusions use IS DISTINCT FROM (locks=%d, sessions=%d); narrow reads no sessions, locks or settings" % (len(locks), len(acts)))
PY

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

# Extract both session SQL templates from the Terraform locals; keep the placeholder for the expected user.
python3 -I - "$TF_FILE" "$WORK" <<'PY'
import os, sys
import re, sys
src = open(sys.argv[1], encoding="utf-8").read()
defs = {}
for l in src.splitlines():
    m = re.match(r'^  (core_check_(?:sql_\w+|session_sql_(?:narrow|wide)))\s+= "(.*)"$', l)
    if m:
        defs[m.group(1)] = m.group(2)
def resolve(name):
    def rep(m):
        ref = m.group(1)
        if ref == "var.core_db_readonly_check.expected_db_user":
            return "__EXPECTED__"
        if ref.startswith("local."):
            return resolve(ref[len("local."):])
        sys.exit("repro: unexpected interpolation " + ref)
    return re.sub(r"\$\{([^}]+)\}", rep, defs[name])
for name, scope in (("core_check_session_sql_narrow", "narrow"), ("core_check_session_sql_wide", "wide")):
    body = resolve(name)
    assert body.count("__EXPECTED__") == 1, "expected exactly one expected-user interpolation in " + scope
    open(os.path.join(sys.argv[2], "session_template_%s.sql" % scope), "w", encoding="utf-8").write(body)
PY

render_sql() { # $1 = expected user name embedded in the SQL, $2 = scope (narrow|wide)
  python3 -I -c 'import sys; print(open(sys.argv[1], encoding="utf-8").read().replace("__EXPECTED__", sys.argv[2]), end="")' "$WORK/session_template_$2.sql" "$1"
}

"$PG_BIN/initdb" -D "$WORK/data" -U postgres --auth=trust -E UTF8 >/dev/null
"$PG_BIN/pg_ctl" -D "$WORK/data" -o "-p $PORT -k $WORK" -l "$WORK/server.log" -w start >/dev/null
PSQL_ADMIN=("$PG_BIN/psql" -X -q -v ON_ERROR_STOP=1 -h "$WORK" -p "$PORT" -U postgres)

cat > "$WORK/roles.sql" <<'SQL'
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
CREATE DATABASE platform_pre;
CREATE DATABASE platform_drift;
SQL
"${PSQL_ADMIN[@]}" -d postgres -f "$WORK/roles.sql" >/dev/null

# Common part: V1 baseline (status CHECK allows ACTIVE and INACTIVE only), flyway history, owner-only objects, grants.
cat > "$WORK/common.sql" <<'SQL'
CREATE SCHEMA identity AUTHORIZATION owner_role;
SET ROLE owner_role;
CREATE TABLE identity.flyway_schema_history (installed_rank int, version text, success boolean, checksum int);
CREATE TABLE identity.platform_accounts (
  id uuid NOT NULL,
  status character varying(20) NOT NULL DEFAULT 'ACTIVE',
  primary_email character varying(255),
  created_at timestamp(6) with time zone NOT NULL,
  updated_at timestamp(6) with time zone NOT NULL,
  CONSTRAINT platform_accounts_pkey PRIMARY KEY (id),
  CONSTRAINT platform_accounts_status_check CHECK (status IN ('ACTIVE', 'INACTIVE'))
);
INSERT INTO identity.flyway_schema_history VALUES (1, '1', true, 42);
INSERT INTO identity.platform_accounts (id, status, created_at, updated_at) VALUES
  ('00000000-0000-0000-0000-000000000001', 'ACTIVE', now(), now()),
  ('00000000-0000-0000-0000-000000000002', 'ACTIVE', now(), now()),
  ('00000000-0000-0000-0000-000000000003', 'INACTIVE', now(), now());
CREATE TABLE identity.owned_tbl (id int);
RESET ROLE;
GRANT USAGE, CREATE ON SCHEMA identity TO tbl_owner;
SET ROLE tbl_owner;
CREATE TABLE identity.owned_by_tbl_owner (id int);
REVOKE ALL ON identity.owned_by_tbl_owner FROM tbl_owner;
RESET ROLE;
REVOKE CREATE ON SCHEMA identity FROM tbl_owner;
GRANT USAGE ON SCHEMA identity TO core_readonly, col_writer, owner_member, set_writer, super_member, predef_member, tbl_owner;
GRANT SELECT ON identity.flyway_schema_history, identity.platform_accounts TO core_readonly, col_writer, owner_member, set_writer, super_member, predef_member, tbl_owner;
GRANT INSERT (primary_email) ON identity.platform_accounts TO col_writer;
GRANT INSERT ON identity.platform_accounts TO writer_role;
SQL

# Post state: V4 (version, status CHECK with SUSPENDED and WITHDRAWN), V5 (dev_ai_access), V6 (shared_signup, reduced mirror).
cat > "$WORK/post.sql" <<'SQL'
SET ROLE owner_role;
ALTER TABLE identity.platform_accounts ADD COLUMN version bigint NOT NULL DEFAULT 0;
ALTER TABLE identity.platform_accounts DROP CONSTRAINT platform_accounts_status_check;
ALTER TABLE identity.platform_accounts ADD CONSTRAINT platform_accounts_status_check CHECK (status IN ('ACTIVE', 'INACTIVE', 'SUSPENDED', 'WITHDRAWN'));
ALTER TABLE identity.platform_accounts ADD COLUMN dev_ai_access varchar(16);
ALTER TABLE identity.platform_accounts ADD CONSTRAINT platform_accounts_dev_ai_access_check CHECK (dev_ai_access IN ('GRANTED', 'REVOKED'));
INSERT INTO identity.platform_accounts (id, status, created_at, updated_at) VALUES ('00000000-0000-0000-0000-000000000004', 'SUSPENDED', now(), now());
CREATE TABLE identity.shared_signup (application_id varchar(43) PRIMARY KEY, state varchar(16) NOT NULL);
RESET ROLE;
SQL

# Drift state: status CHECK missing and a value outside the allowed list (must be grouped as 기타, never printed).
cat > "$WORK/drift.sql" <<'SQL'
SET ROLE owner_role;
ALTER TABLE identity.platform_accounts DROP CONSTRAINT platform_accounts_status_check;
INSERT INTO identity.platform_accounts (id, status, created_at, updated_at) VALUES ('00000000-0000-0000-0000-000000000005', 'LEGACY_X', now(), now());
RESET ROLE;
SQL

for pair in "platform_pre:" "platform_drift:drift" "platform:post"; do
  db="${pair%%:*}"; extra="${pair#*:}"
  "${PSQL_ADMIN[@]}" -d "$db" -f "$WORK/common.sql" >/dev/null
  if [ -n "$extra" ]; then "${PSQL_ADMIN[@]}" -d "$db" -f "$WORK/$extra.sql" >/dev/null; fi
done

FAILS=0
run_case() {
  # $1 = label, $2 = session user, $3 = expected user name embedded in the SQL, $4 = fail|pass, $5 = expected gate message (fail only)
  local label="$1" user="$2" expected="$3" want="$4" wantmsg="${5:-}" sql out rc
  sql="$(render_sql "$expected" narrow)"
  set +e
  out="$("$PG_BIN/psql" -X -q -v ON_ERROR_STOP=1 -h "$WORK" -p "$PORT" -U "$user" -d platform -c "$sql" 2>&1)"
  rc=$?
  set -e
  local got gate_msg="" ok=0
  if [ "$rc" -ne 0 ]; then got=fail; gate_msg="$(printf '%s\n' "$out" | grep -o 'gate: [^"]*' | head -1 || true)"; else got=pass; fi
  if [ "$want" = "pass" ]; then
    if [ "$got" = "pass" ] && printf '%s\n' "$out" | grep -q label; then ok=1; fi
  else
    if [ "$got" = "fail" ] && ! printf '%s\n' "$out" | grep -q label && [ -n "$wantmsg" ] && printf '%s\n' "$out" | grep -qF "gate: $wantmsg"; then ok=1; fi
  fi
  [ "$ok" = "1" ] || FAILS=$((FAILS + 1))
  printf '%-34s user=%-13s want=%-4s got=%-4s rc=%s %s %s\n' "$label" "$user" "$want" "$got" "$rc" \
    "$([ "$ok" = "1" ] && echo OK || echo MISMATCH)" "${gate_msg:+[$gate_msg]}"
}

# Report run: fixed-format output (-A, '|' separator). Arguments:
#  $1 label, $2 db, $3 expected schema row, $4 expected status groups (";"-joined), $5 expected open|over60|unreadable,
#  $6 expected lock rows (";"-joined, "" = none), $7 minimum virtualxid count, $8 oldest expectation:
#  skip | 확인 불가 | 없음 | num1 (numeric >= 1) | num60 (numeric >= 60)
run_report() {
  local label="$1" db="$2" want_schema="$3" want_status="$4" want_tx="$5" want_locks="$6" min_vx="$7" oldest_want="$8"
  local sql out rc got_schema got_status tx_row got_tx got_oldest got_locks got_vx ok=1
  set +e  # empty grep matches (no lock rows, no tx row) are valid results here, not script failures
  sql="$(render_sql core_readonly wide)"
  set +e
  out="$("$PG_BIN/psql" -X -q -A -F '|' -v ON_ERROR_STOP=1 -h "$WORK" -p "$PORT" -U core_readonly -d "$db" -c "$sql" 2>&1)"
  rc=$?
  got_schema="$(printf '%s\n' "$out" | grep -A1 '^platform_accounts_version_column|' | tail -1)"
  got_status="$(printf '%s\n' "$out" | grep -E '^[1-5]\|(ACTIVE|INACTIVE|SUSPENDED|WITHDRAWN|기타)\|' | paste -sd';' -)"
  tx_row="$(printf '%s\n' "$out" | grep -A1 '^visible_open_transactions|' | tail -1)"
  got_tx="$(printf '%s' "$tx_row" | cut -d'|' -f1,2)|$(printf '%s' "$tx_row" | cut -d'|' -f4)"
  got_oldest="$(printf '%s' "$tx_row" | cut -d'|' -f3)"
  got_locks="$(printf '%s\n' "$out" | grep -E '^(AccessShare|RowShare|RowExclusive|ShareUpdateExclusive|Share|ShareRowExclusive|Exclusive|AccessExclusive)Lock\|[0-9]+\|[0-9]+$' | paste -sd';' -)"
  got_vx="$(printf '%s\n' "$out" | grep -A1 '^virtualxid_held_cluster_wide_excl_self$' | tail -1)"
  [ "$rc" -eq 0 ] || ok=0
  [ "$got_schema" = "$want_schema" ] || ok=0
  [ "$got_status" = "$want_status" ] || ok=0
  [ "$got_tx" = "$want_tx" ] || ok=0
  [ "$got_locks" = "$want_locks" ] || ok=0
  case "$got_vx" in ''|*[!0-9]*) ok=0 ;; *) [ "$got_vx" -ge "$min_vx" ] || ok=0 ;; esac
  case "$oldest_want" in
    skip) ;;
    num1|num60)
      local need=1; [ "$oldest_want" = "num60" ] && need=60
      case "$got_oldest" in ''|*[!0-9]*) ok=0 ;; *) [ "$got_oldest" -ge "$need" ] || ok=0 ;; esac ;;
    *) [ "$got_oldest" = "$oldest_want" ] || ok=0 ;;
  esac
  printf '%s\n' "$out" | grep -qx '3s' || ok=0
  printf '%s\n' "$out" | grep -qx '30s' || ok=0
  [ "$ok" = "1" ] || FAILS=$((FAILS + 1))
  printf '%-30s db=%-15s rc=%s %s\n' "$label" "$db" "$rc" "$([ "$ok" = "1" ] && echo OK || echo MISMATCH)"
  printf '    schema: %s\n    status: %s\n    tx(visible_open|visible_over60|unreadable): %s | visible_oldest: %s\n    locks(mode|held|waiting): %s\n    virtualxid(cluster, excl self): %s\n' \
    "$got_schema" "$got_status" "$got_tx" "$got_oldest" "${got_locks:-none}" "$got_vx"
}

# Narrow report (RPL-548): only the Flyway history and the status counts. Expect both result sets and no session,
# lock, settings, column or constraint output.
run_narrow() {
  local label="$1" db="$2" want_status="$3" sql out rc got_status ok=1
  sql="$(render_sql core_readonly narrow)"
  set +e
  out="$("$PG_BIN/psql" -X -q -A -F '|' -v ON_ERROR_STOP=1 -h "$WORK" -p "$PORT" -U core_readonly -d "$db" -c "$sql" 2>&1)"
  rc=$?
  set -e
  got_status="$(printf '%s\n' "$out" | grep -E '^[1-5]\|(ACTIVE|INACTIVE|SUSPENDED|WITHDRAWN|기타)\|' | paste -sd';' -)"
  [ "$rc" -eq 0 ] || ok=0
  [ "$got_status" = "$want_status" ] || ok=0
  printf '%s\n' "$out" | grep -qx 'version|success|checksum' || ok=0
  printf '%s\n' "$out" | grep -qx '1|t|42' || ok=0
  if printf '%s\n' "$out" | grep -qE 'visible_|virtualxid|lock_mode|server_version|shared_signup|platform_accounts_count|^3s$|^30s$'; then ok=0; fi
  [ "$ok" = "1" ] || FAILS=$((FAILS + 1))
  printf '%-30s db=%-15s rc=%s %s\n    status: %s\n' "$label" "$db" "$rc" "$([ "$ok" = "1" ] && echo OK || echo MISMATCH)" "$got_status"
}

run_case "a column INSERT only"        col_writer   col_writer   fail "direct write privilege on an identity table or column"
run_case "b member of owner role"      owner_member owner_member fail "session user has role membership"
run_case "c NOINHERIT, SET to writer"  set_writer   set_writer   fail "session user has role membership"
run_case "e member of rds_superuser"   super_member  super_member fail "session user has role membership"
run_case "g pg_write_all_data NOINH+SET" predef_member  predef_member    fail "session user has role membership"
run_case "h owner revoked own privileges" tbl_owner   tbl_owner     fail "session user owns an identity table"
run_case "d normal read-only user"     core_readonly core_readonly pass
run_case "f control: name mismatch"    core_readonly other_user   fail "session user is not the expected read-only user"

# Schema states. unreadable = sessions whose state is hidden (usename visible) in this database only.
POST_STATUS="1|ACTIVE|2;2|INACTIVE|1;3|SUSPENDED|1;4|WITHDRAWN|0;5|기타|0"
run_narrow "narrow (approved queries only)" platform "$POST_STATUS"

run_report "pre-V4 (V1 only)" platform_pre "없음|없음|있음|없음|없음" \
  "1|ACTIVE|2;2|INACTIVE|1;3|SUSPENDED|0;4|WITHDRAWN|0;5|기타|0" "0|0|0" "" 0 없음
run_report "post (V4-V6 mirror)" platform "있음|있음|있음|있음|있음" "$POST_STATUS" "0|0|0" "" 0 없음
run_report "drift (CHECK gone, LEGACY_X)" platform_drift "없음|없음|없음|없음|없음" \
  "1|ACTIVE|2;2|INACTIVE|1;3|SUSPENDED|0;4|WITHDRAWN|0;5|기타|1" "0|0|0" "" 0 없음

# Phase 1: only another role holds a transaction open (no table touched). Expect: no visible transaction, one unreadable
# session, oldest = 확인 불가, no platform_accounts lock, at least one virtualxid (cluster-wide upper bound).
{ printf 'BEGIN;\nSELECT 1;\n'; sleep 12; printf 'COMMIT;\n'; } | "$PG_BIN/psql" -X -q -h "$WORK" -p "$PORT" -U tbl_owner -d platform >/dev/null 2>&1 &
P1=$!
sleep 4
run_report "P1 other role tx only" platform "있음|있음|있음|있음|있음" "$POST_STATUS" "0|0|1" "" 1 확인\ 불가
wait "$P1" || true

# Phase 2: another role reads platform_accounts and keeps the transaction open. Expect: one AccessShareLock held on the
# table (relation lock, visible to every role), oldest = 확인 불가.
{ printf 'BEGIN;\nSELECT count(*) FROM identity.platform_accounts;\n'; sleep 12; printf 'COMMIT;\n'; } | "$PG_BIN/psql" -X -q -h "$WORK" -p "$PORT" -U tbl_owner -d platform >/dev/null 2>&1 &
P2=$!
sleep 4
run_report "P2 other role reads table" platform "있음|있음|있음|있음|있음" "$POST_STATUS" "0|0|1" "AccessShareLock|1|0" 1 확인\ 불가
wait "$P2" || true

# Phase 3: the check role's own transaction is visible, plus one other-role session. Early and late (about 62 s later).
{ printf 'BEGIN;\nSELECT 1;\n'; sleep 70; printf 'COMMIT;\n'; } | "$PG_BIN/psql" -X -q -h "$WORK" -p "$PORT" -U core_readonly -d platform >/dev/null 2>&1 &
BG1=$!
{ printf 'BEGIN;\nSELECT 1;\n'; sleep 70; printf 'COMMIT;\n'; } | "$PG_BIN/psql" -X -q -h "$WORK" -p "$PORT" -U tbl_owner -d platform >/dev/null 2>&1 &
BG2=$!
sleep 3
run_report "P3 early (own role visible)" platform "있음|있음|있음|있음|있음" "$POST_STATUS" "1|0|1" "" 2 num1
sleep 62
run_report "P3 late (over 60 s)" platform "있음|있음|있음|있음|있음" "$POST_STATUS" "1|1|1" "" 2 num60
wait "$BG1" "$BG2" 2>/dev/null || true

echo "mismatches: $FAILS"
[ "$FAILS" -eq 0 ]
