#!/usr/bin/env bash
# Script tests for identity-db-task.sh (RPL-548). LOCAL ONLY: CI does not run this file (CI runs terraform test).
# No AWS, no real database: psql, wget and flyway are fakes on PATH. The chain driver below runs the stages in the same
# order as the ECS task definition: pre (psql) -> flyway (only if pre exited 0) -> post (only if flyway exited 0).
# Task success = post exited 0. Each scenario states the exit code, the verdict line, and how many times psql and flyway ran.
# Mutant runs drop one rule (post verdict, sha256 check) and must make the matching scenario FAIL.
# Usage: bash tests/identity-db-task-script.sh [path-to-identity-db-task.sh]
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="${1:-$HERE/../identity-db-task.sh}"
SECRET_VALUE="pw-test-not-real-0123456789abcdefghij"
COMMIT="0123456789abcdef0123456789abcdef01234567"
NAMES="V1__identity_schema.sql V2__refresh_session_single_account.sql V3__carelog_registration_operation.sql V4__account_status_lifecycle.sql V5__dev_ai_access_eligibility.sql V6__shared_signup.sql"
# Same settings as the production psql containers (tf locals: identity_psql_env).
PROD_PGOPTIONS="-c search_path=pg_catalog -c lock_timeout=3s -c default_transaction_read_only=on"

ROOT="$(mktemp -d)"
trap 'rm -rf "$ROOT"' EXIT
PASS_COUNT=0
FAIL_COUNT=0

sha_of() { printf 'content of %s\n' "$1" | sha256sum | cut -d' ' -f1; }
CA_SHA="$(printf 'fake ca\n' | sha256sum | cut -d' ' -f1)"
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
# Records one line per call. The Nth call returns the Nth line of psql.rc (0 when missing).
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
# wget -q -O <file> <url>: "content of <name>" for migration URLs, a fixed body for the CA bundle.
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

# run_stage <stage> <dir> <out> : one container. Env matches the task definition (secrets + plain values).
run_stage() {
  stage="$1"; dir="$2"; out="$3"
  env -i PATH="$dir/bin:/usr/local/bin:/usr/bin:/bin" FAKE_DIR="$dir" FAKE_WGET_CA_FAIL="${FAKE_WGET_CA_FAIL:-0}" \
    PGHOST="db.internal.example" PGPORT=5432 PGDATABASE=platform PGSSLMODE=verify-full PGCONNECT_TIMEOUT=60 \
    PGOPTIONS="$PROD_PGOPTIONS" RDS_CA_URL="https://ca.example/bundle.pem" IDENTITY_RDS_CA_SHA256="${CA_SHA_OVERRIDE:-$CA_SHA}" \
    IDENTITY_STAGE="$stage" IDENTITY_EXPECTED_VERSION="$EXPV" IDENTITY_EXPECTED_OWNER="identity_owner" \
    IDENTITY_DB_USER="identity_owner" IDENTITY_DB_PASSWORD="$SECRET_VALUE" IDENTITY_RUNTIME_USER="${RUNTIME_USER_OVERRIDE:-identity_owner}" \
    IDENTITY_MIGRATION_SHA="$COMMIT" IDENTITY_MIGRATION_SHA256="$SHALIST" \
    IDENTITY_DB_WORKDIR="$dir/work" IDENTITY_DB_SCRATCH="$dir" IDENTITY_DB_RETRY_SLEEP=0 \
    sh -c "$(cat "$SCRIPT_UNDER_TEST")" > "$out" 2>&1
  return $?
}

# run_case <name> <action> <expected_version> <psql_rc_lines> <flyway_rc> <override_name> <override_sha>
# Uses the globals SCRIPT_UNDER_TEST, EXPV, SHALIST (set by the caller) only through run_stage.
run_case() {
  name="$1"; action="$2"; EXPV="$3"; psqlrc="$4"; FLYRC="$5"; ovname="$6"; ovsha="$7"
  dir="$ROOT/$name"; make_fakes "$dir"
  printf '%s\n' $psqlrc > "$dir/psql.rc"
  SHALIST="$(build_sha_list "$ovname" "$ovsha")"
  RESULT_RC=0; RESULT_OUT="$dir/out-all.txt"; : > "$RESULT_OUT"
  if [ "$action" = check ]; then
    run_stage check "$dir" "$dir/out-check.txt"; RESULT_RC=$?
    cat "$dir/out-check.txt" >> "$RESULT_OUT"
  else
    # pre: verdict + fetch + sha256. Its output must never carry VERDICT=PASS.
    run_stage pre "$dir" "$dir/out-pre.txt"; rc=$?
    cat "$dir/out-pre.txt" >> "$RESULT_OUT"
    if [ "$rc" -ne 0 ]; then RESULT_RC=$rc; else
      # Flyway container: starts only after pre SUCCESS. It sees the work volume read-only (not modelled further).
      flyway_rc=0; PATH="$dir/bin:/usr/bin:/bin" FAKE_DIR="$dir" FAKE_FLYWAY_RC="$FLYRC" flyway migrate || flyway_rc=$?
      if [ "$flyway_rc" -ne 0 ]; then RESULT_RC=$flyway_rc; else
        # post: starts only after flyway SUCCESS; the only stage that may print VERDICT=PASS.
        EXPV=6; run_stage post "$dir" "$dir/out-post.txt"; RESULT_RC=$?
        cat "$dir/out-post.txt" >> "$RESULT_OUT"
      fi
    fi
  fi
  RESULT_PSQL=$(cat "$dir/psql.n" 2>/dev/null || echo 0)
  RESULT_FLYWAY=0
  if [ -f "$dir/flyway.log" ]; then RESULT_FLYWAY=$(wc -l < "$dir/flyway.log" | tr -d ' '); fi
  RESULT_DIR="$dir"
}

expect() {
  elabel="$1"; ok="$2"
  if [ "$ok" = 0 ]; then
    PASS_COUNT=$((PASS_COUNT + 1)); echo "ok   $elabel"
  else
    FAIL_COUNT=$((FAIL_COUNT + 1)); echo "FAIL $elabel"
  fi
}

verdict_is() { grep -q "^VERDICT=$1\$" "$RESULT_OUT"; }
# Scans every run folder (all cases, fake logs, outputs, mutant scripts): the password must not appear anywhere.
no_secret() { ! grep -rq "$SECRET_VALUE" "$ROOT"; }

run_suite() {
  SCRIPT_UNDER_TEST="$1"; tag="$2"
  CA_SHA_OVERRIDE=""

  run_case check_pass check 3 "0" 0 "" ""
  expect "$tag check passes: exit 0, VERDICT=PASS, psql once, flyway never" "$(
    [ "$RESULT_RC" = 0 ] && verdict_is PASS && [ "$RESULT_PSQL" = 1 ] && [ "$RESULT_FLYWAY" = 0 ]; echo $?)"

  run_case check_verdict_fail check 3 "3" 0 "" ""
  expect "$tag check verdict mismatch: non-zero, VERDICT=FAIL, no PASS line" "$(
    [ "$RESULT_RC" != 0 ] && verdict_is FAIL && ! verdict_is PASS; echo $?)"

  run_case check_retry check 3 "2 2 0" 0 "" ""
  expect "$tag connection retry: two wake-up failures then success is PASS with 3 psql calls" "$(
    [ "$RESULT_RC" = 0 ] && verdict_is PASS && [ "$RESULT_PSQL" = 3 ]; echo $?)"

  run_case check_retry_exhausted check 3 "2 2 2" 0 "" ""
  expect "$tag connection never up: 3 tries then FAIL, no false PASS" "$(
    [ "$RESULT_RC" != 0 ] && [ "$RESULT_PSQL" = 3 ] && verdict_is FAIL && ! verdict_is PASS; echo $?)"

  run_case migrate_precheck_fail migrate 3 "3" 0 "" ""
  expect "$tag migrate precheck fails: flyway and post never run, FAIL" "$(
    [ "$RESULT_RC" != 0 ] && [ "$RESULT_FLYWAY" = 0 ] && [ "$RESULT_PSQL" = 1 ] && verdict_is FAIL && ! verdict_is PASS; echo $?)"

  run_case migrate_sha_mismatch migrate 3 "0" 0 "V4__account_status_lifecycle.sql" "0000000000000000000000000000000000000000000000000000000000000000"
  expect "$tag migrate sha256 mismatch on V4: pre stops, flyway never runs, FAIL" "$(
    [ "$RESULT_RC" != 0 ] && [ "$RESULT_FLYWAY" = 0 ] && verdict_is FAIL; echo $?)"

  run_case migrate_flyway_fail migrate 3 "0" 1 "" ""
  expect "$tag flyway fails: post never runs (1 psql call), FAIL" "$(
    [ "$RESULT_RC" != 0 ] && [ "$RESULT_FLYWAY" = 1 ] && [ "$RESULT_PSQL" = 1 ] && ! verdict_is PASS; echo $?)"

  run_case migrate_postcheck_fail migrate 3 "0 3" 0 "" ""
  expect "$tag flyway ok but post-apply verdict fails: FAIL, never PASS" "$(
    [ "$RESULT_RC" != 0 ] && [ "$RESULT_FLYWAY" = 1 ] && [ "$RESULT_PSQL" = 2 ] && verdict_is FAIL && ! verdict_is PASS; echo $?)"

  run_case migrate_pass migrate 3 "0 0" 0 "" ""
  expect "$tag full migrate: exit 0, VERDICT=PASS once, flyway once, two verdicts" "$(
    [ "$RESULT_RC" = 0 ] && [ "$RESULT_FLYWAY" = 1 ] && [ "$RESULT_PSQL" = 2 ] && verdict_is PASS && [ "$(grep -c '^VERDICT=PASS$' "$RESULT_OUT")" = 1 ]; echo $?)"

  expect "$tag pre stage never prints VERDICT=PASS (only post can)" "$(
    ! grep -q '^VERDICT=PASS$' "$RESULT_DIR/out-pre.txt"; echo $?)"

  expect "$tag password never in any output, fake log or file of any run folder" "$(no_secret; echo $?)"

  RUNTIME_USER_OVERRIDE=identity_runtime run_case migrate_runtime_other migrate 3 "0" 0 "" ""
  expect "$tag migrate with a different runtime account: refused before any DB call" "$(
    [ "$RESULT_RC" != 0 ] && [ "$RESULT_PSQL" = 0 ] && [ "$RESULT_FLYWAY" = 0 ]; echo $?)"

  run_case migrate_at_six migrate 6 "0" 0 "" ""
  expect "$tag migrate with expected version 6 is refused (nothing to apply)" "$(
    [ "$RESULT_RC" != 0 ] && [ "$RESULT_FLYWAY" = 0 ] && [ "$RESULT_PSQL" = 0 ]; echo $?)"

  FAKE_WGET_CA_FAIL=1 run_case ca_download_fail migrate 3 "0" 0 "" ""
  expect "$tag CA bundle download fails: stop before any DB call" "$(
    [ "$RESULT_RC" != 0 ] && [ "$RESULT_PSQL" = 0 ] && [ "$RESULT_FLYWAY" = 0 ]; echo $?)"

  CA_SHA_OVERRIDE="0000000000000000000000000000000000000000000000000000000000000000" run_case ca_sha_mismatch migrate 3 "0" 0 "" ""
  expect "$tag CA bundle sha256 differs from the input: stop before any DB call" "$(
    [ "$RESULT_RC" != 0 ] && [ "$RESULT_PSQL" = 0 ] && [ "$RESULT_FLYWAY" = 0 ]; echo $?)"
  CA_SHA_OVERRIDE=""
}

# 1. The real script.
run_suite "$SCRIPT" "[script]"

# 2. Mutant A: drop the post-apply verdict. migrate_postcheck_fail must then report PASS, which the real script forbids.
MUT_A="$ROOT/mutant-a.sh"
sed -e 's/^    verdict_check 6 .*$/    true/' "$SCRIPT" > "$MUT_A"
if cmp -s "$SCRIPT" "$MUT_A"; then echo "FAIL mutant A did not change the script"; FAIL_COUNT=$((FAIL_COUNT + 1)); fi
SCRIPT_UNDER_TEST="$MUT_A"
run_case mutant_a_postcheck migrate 3 "0 3" 0 "" ""
expect "mutant A (no post-apply verdict) is caught: a failing post-check would report PASS" "$(
  [ "$RESULT_RC" = 0 ] && verdict_is PASS; echo $?)"

# 3. Mutant B: drop the sha256 comparison. A wrong V4 hash must then reach Flyway.
MUT_B="$ROOT/mutant-b.sh"
sed -e 's/^    \[ "\$got" = "\$want" \] .*$/    true/' "$SCRIPT" > "$MUT_B"
if cmp -s "$SCRIPT" "$MUT_B"; then echo "FAIL mutant B did not change the script"; FAIL_COUNT=$((FAIL_COUNT + 1)); fi
SCRIPT_UNDER_TEST="$MUT_B"
run_case mutant_b_sha migrate 3 "0 0" 0 "V4__account_status_lifecycle.sql" "0000000000000000000000000000000000000000000000000000000000000000"
expect "mutant B (no sha256 check) is caught: flyway would run on a wrong file" "$(
  [ "$RESULT_FLYWAY" = 1 ]; echo $?)"

echo "RESULT pass=$PASS_COUNT fail=$FAIL_COUNT"
[ "$FAIL_COUNT" = 0 ]
