#!/usr/bin/env bash
# Script tests for identity-db-task.sh (RPL-548). No AWS, no real database: psql, wget and flyway are fakes on PATH.
# Each scenario states the exact exit code, the verdict line, and how many times psql and flyway ran.
# Mutant runs drop one rule (post-apply verdict, sha256 check) and must make the matching scenario FAIL.
# Usage: bash tests/identity-db-task-script.sh [path-to-identity-db-task.sh]
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="${1:-$HERE/../identity-db-task.sh}"
SECRET_VALUE="pw-test-not-real-0123456789abcdefghij"
COMMIT="0123456789abcdef0123456789abcdef01234567"
NAMES="V1__identity_schema.sql V2__refresh_session_single_account.sql V3__carelog_registration_operation.sql V4__account_status_lifecycle.sql V5__dev_ai_access_eligibility.sql V6__shared_signup.sql"

ROOT="$(mktemp -d)"
trap 'rm -rf "$ROOT"' EXIT
PASS_COUNT=0
FAIL_COUNT=0

# Expected SHA-256 of the fake file content "content of <name>" (the fake wget writes exactly that line).
sha_of() { printf 'content of %s\n' "$1" | sha256sum | cut -d' ' -f1; }
build_sha_list() {
  list=""
  for n in $NAMES; do
    s="$(sha_of "$n")"
    if [ -n "$1" ] && [ "$n" = "$1" ]; then s="$2"; fi
    list="${list:+$list,}$n:$s"
  done
  printf '%s' "$list"
}

make_fakes() {
  dir="$1"; mkdir -p "$dir/bin" "$dir/work"
  cat > "$dir/bin/psql" <<'FAKE'
#!/bin/sh
# Records one line per call. The Nth call returns the Nth line of psql.rc (0 when missing). No argv secret is expected.
n=$(cat "$FAKE_DIR/psql.n" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" > "$FAKE_DIR/psql.n"
echo "call $n args: $*" >> "$FAKE_DIR/psql.log"
rc=$(sed -n "${n}p" "$FAKE_DIR/psql.rc" 2>/dev/null); [ -n "$rc" ] || rc=0
exit "$rc"
FAKE
  cat > "$dir/bin/flyway" <<'FAKE'
#!/bin/sh
echo "flyway called" >> "$FAKE_DIR/flyway.log"
exit "${FAKE_FLYWAY_RC:-0}"
FAKE
  cat > "$dir/bin/wget" <<'FAKE'
#!/bin/sh
# wget -q -O <file> <url>: writes "content of <name>" for migration URLs and a fixed body for the CA bundle.
out=""; url=""
while [ $# -gt 0 ]; do
  case "$1" in -O) out="$2"; shift 2 ;; -q) shift ;; *) url="$1"; shift ;; esac
done
case "$url" in
  *"/platform-core/identity/src/main/resources/db/migration/"*) name="${url##*/}"; printf 'content of %s\n' "$name" > "$out" ;;
  *) [ "${FAKE_WGET_CA_FAIL:-0}" = 1 ] && exit 1; printf 'fake ca\n' > "$out" ;;
esac
exit 0
FAKE
  chmod +x "$dir/bin/psql" "$dir/bin/flyway" "$dir/bin/wget"
  : > "$dir/psql.rc"
}

# run_case <name> <action> <expected_version> <psql_rc_lines> <flyway_rc> <expected_sha_override_name> <expected_sha_override> <script>
run_case() {
  name="$1"; action="$2"; expv="$3"; psqlrc="$4"; flyrc="$5"; ovname="$6"; ovsha="$7"; script="$8"
  dir="$ROOT/$name"; make_fakes "$dir"
  printf '%s\n' $psqlrc > "$dir/psql.rc"
  shalist="$(build_sha_list "$ovname" "$ovsha")"
  out="$dir/out.txt"
  env -i PATH="$dir/bin:/usr/local/bin:/usr/bin:/bin" FAKE_DIR="$dir" FAKE_FLYWAY_RC="$flyrc" FAKE_WGET_CA_FAIL="${FAKE_WGET_CA_FAIL:-0}" \
    PGHOST="db.internal.example" PGPORT=5432 PGDATABASE=platform PGSSLMODE=verify-full PGCONNECT_TIMEOUT=60 \
    PGOPTIONS="-c search_path=pg_catalog -c lock_timeout=3s" RDS_CA_URL="https://ca.example/bundle.pem" \
    IDENTITY_DB_ACTION="$action" IDENTITY_EXPECTED_VERSION="$expv" IDENTITY_EXPECTED_OWNER="identity_owner" \
    IDENTITY_DB_USER="identity_owner" IDENTITY_DB_PASSWORD="$SECRET_VALUE" IDENTITY_RUNTIME_USER="${RUNTIME_USER_OVERRIDE:-identity_owner}" \
    IDENTITY_MIGRATION_SHA="$COMMIT" IDENTITY_MIGRATION_SHA256="$shalist" \
    IDENTITY_DB_WORKDIR="$dir/work" IDENTITY_DB_RETRY_SLEEP=0 \
    sh -c "$(cat "$script")" > "$out" 2>&1
  rc=$?
  psql_calls=$(cat "$dir/psql.n" 2>/dev/null || echo 0)
  flyway_calls=0
  if [ -f "$dir/flyway.log" ]; then flyway_calls=$(wc -l < "$dir/flyway.log" | tr -d ' '); fi
  echo "$name rc=$rc psql=$psql_calls flyway=$flyway_calls" > "$dir/summary.txt"
  cat "$dir/summary.txt" >> "$ROOT/all.txt"
  eval "RESULT_RC=$rc RESULT_PSQL=$psql_calls RESULT_FLYWAY=$flyway_calls RESULT_OUT=\"$out\" RESULT_DIR=\"$dir\""
}

expect() {
  # expect <label> <condition-result 0|1> [detail]
  elabel="$1"; ok="$2"
  if [ "$ok" = 0 ]; then
    PASS_COUNT=$((PASS_COUNT + 1)); echo "ok   $elabel"
  else
    FAIL_COUNT=$((FAIL_COUNT + 1)); echo "FAIL $elabel"
  fi
}

verdict_is() { grep -q "^VERDICT=$1\$" "$RESULT_OUT"; }
no_secret() { ! grep -rq "$SECRET_VALUE" "$RESULT_DIR"; }

run_suite() {
  script="$1"; tag="$2"

  run_case check_pass check 3 "0" 0 "" "" "$script"
  expect "$tag check passes: exit 0, VERDICT=PASS, psql once, flyway never" "$(
    [ "$RESULT_RC" = 0 ] && verdict_is PASS && [ "$RESULT_PSQL" = 1 ] && [ "$RESULT_FLYWAY" = 0 ]; echo $?)"

  run_case check_verdict_fail check 3 "3" 0 "" "" "$script"
  expect "$tag check verdict mismatch: non-zero, VERDICT=FAIL, no PASS line" "$(
    [ "$RESULT_RC" != 0 ] && verdict_is FAIL && ! verdict_is PASS; echo $?)"

  run_case check_retry check 3 "2 2 0" 0 "" "" "$script"
  expect "$tag connection retry: two wake-up failures then success is PASS with 3 psql calls" "$(
    [ "$RESULT_RC" = 0 ] && verdict_is PASS && [ "$RESULT_PSQL" = 3 ]; echo $?)"

  run_case check_retry_exhausted check 3 "2 2 2" 0 "" "" "$script"
  expect "$tag connection never up: 3 tries then FAIL, no false PASS" "$(
    [ "$RESULT_RC" != 0 ] && [ "$RESULT_PSQL" = 3 ] && verdict_is FAIL && ! verdict_is PASS; echo $?)"

  run_case migrate_precheck_fail migrate 3 "3" 0 "" "" "$script"
  expect "$tag migrate precheck fails: nothing applied (flyway never runs), FAIL" "$(
    [ "$RESULT_RC" != 0 ] && [ "$RESULT_FLYWAY" = 0 ] && verdict_is FAIL && ! verdict_is PASS; echo $?)"

  run_case migrate_sha_mismatch migrate 3 "0" 0 "V4__account_status_lifecycle.sql" "0000000000000000000000000000000000000000000000000000000000000000" "$script"
  expect "$tag migrate sha256 mismatch on V4: flyway never runs, FAIL" "$(
    [ "$RESULT_RC" != 0 ] && [ "$RESULT_FLYWAY" = 0 ] && verdict_is FAIL; echo $?)"

  run_case migrate_flyway_fail migrate 3 "0" 1 "" "" "$script"
  expect "$tag flyway fails: FAIL, no post-check after it (1 psql call)" "$(
    [ "$RESULT_RC" != 0 ] && [ "$RESULT_FLYWAY" = 1 ] && [ "$RESULT_PSQL" = 1 ] && verdict_is FAIL && ! verdict_is PASS; echo $?)"

  run_case migrate_postcheck_fail migrate 3 "0 3" 0 "" "" "$script"
  expect "$tag flyway ok but post-apply verdict fails: FAIL, never PASS" "$(
    [ "$RESULT_RC" != 0 ] && [ "$RESULT_FLYWAY" = 1 ] && [ "$RESULT_PSQL" = 2 ] && verdict_is FAIL && ! verdict_is PASS; echo $?)"

  run_case migrate_pass migrate 3 "0 0" 0 "" "" "$script"
  expect "$tag full migrate: exit 0, VERDICT=PASS, flyway once, two verdicts" "$(
    [ "$RESULT_RC" = 0 ] && [ "$RESULT_FLYWAY" = 1 ] && [ "$RESULT_PSQL" = 2 ] && verdict_is PASS; echo $?)"

  expect "$tag password never in output, fake logs or argv" "$(no_secret; echo $?)"

  RUNTIME_USER_OVERRIDE=identity_runtime run_case migrate_runtime_other migrate 3 "0" 0 "" "" "$script"
  expect "$tag migrate with a different runtime account: refused before any DB call" "$(
    [ "$RESULT_RC" != 0 ] && [ "$RESULT_PSQL" = 0 ] && [ "$RESULT_FLYWAY" = 0 ]; echo $?)"

  run_case bad_action apply 3 "0" 0 "" "" "$script"
  expect "$tag action other than check or migrate is refused before any DB call" "$(
    [ "$RESULT_RC" != 0 ] && [ "$RESULT_PSQL" = 0 ] && verdict_is FAIL; echo $?)"

  run_case migrate_at_six migrate 6 "0" 0 "" "" "$script"
  expect "$tag migrate with expected version 6 is refused (nothing to apply)" "$(
    [ "$RESULT_RC" != 0 ] && [ "$RESULT_FLYWAY" = 0 ] && [ "$RESULT_PSQL" = 0 ]; echo $?)"

  FAKE_WGET_CA_FAIL=1 run_case ca_download_fail migrate 3 "0" 0 "" "" "$script"
  expect "$tag CA bundle download fails: stop before any DB call" "$(
    [ "$RESULT_RC" != 0 ] && [ "$RESULT_PSQL" = 0 ] && [ "$RESULT_FLYWAY" = 0 ]; echo $?)"
}

# 1. The real script.
run_suite "$SCRIPT" "[script]"

# 2. Mutant A: drop the post-apply verdict. Scenario migrate_postcheck_fail must then FAIL (it would report PASS).
MUT_A="$ROOT/mutant-a.sh"
sed -e 's/^verdict_check 6 .*$/true/' "$SCRIPT" > "$MUT_A"
if cmp -s "$SCRIPT" "$MUT_A"; then echo "FAIL mutant A did not change the script"; FAIL_COUNT=$((FAIL_COUNT + 1)); fi
run_case mutant_a_postcheck migrate 3 "0 3" 0 "" "" "$MUT_A"
# Caught = the mutant reports PASS on a failing post-check, which the real script's scenario above forbids.
expect "mutant A (no post-apply verdict) is caught: a failing post-check would report PASS" "$(
  [ "$RESULT_RC" = 0 ] && verdict_is PASS; echo $?)"

# 3. Mutant B: drop the sha256 comparison. A wrong V4 hash must then reach Flyway (the scenario must notice).
MUT_B="$ROOT/mutant-b.sh"
sed -e 's/^  \[ "\$got" = "\$want" \] .*$/true/' "$SCRIPT" > "$MUT_B"
if cmp -s "$SCRIPT" "$MUT_B"; then echo "FAIL mutant B did not change the script"; FAIL_COUNT=$((FAIL_COUNT + 1)); fi
run_case mutant_b_sha migrate 3 "0 0" 0 "V4__account_status_lifecycle.sql" "0000000000000000000000000000000000000000000000000000000000000000" "$MUT_B"
# Caught = flyway runs on a file whose sha256 does not match the pin (the real script forbids this).
expect "mutant B (no sha256 check) is caught: flyway would run on a wrong file" "$(
  [ "$RESULT_FLYWAY" = 1 ]; echo $?)"

echo "RESULT pass=$PASS_COUNT fail=$FAIL_COUNT"
[ "$FAIL_COUNT" = 0 ]
