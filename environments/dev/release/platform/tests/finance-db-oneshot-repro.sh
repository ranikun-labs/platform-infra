#!/usr/bin/env bash
# Runs the one-shot Finance DB check for real against a throwaway PostgreSQL 16 (Docker, no AWS, no CI job).
# `terraform plan` (offline, fake inputs) renders the task definition, and each case
# runs its image, command and environment (including SESSION_SQL) as they are, on migrations applied by real Flyway.
#
# The admin is NOT a superuser. It imitates an RDS admin: LOGIN CREATEDB CREATEROLE, owner of the Finance objects, member of
# a rds_superuser role that holds the predefined read and write roles. That membership is an ASSUMPTION: AWS does not
# document it. The "switch refused" cases show what happens when it does not hold.
#
# Replaced locally: RDS_CA_URL is a local plain-HTTP server with a throwaway CA (the DB connection is still verify-full),
# PGUSER and PGPASSWORD are local values instead of the secret, PGDATABASE is one database per case.
#
# Usage: FINANCE_MIGRATIONS_DIR=<finance-harness-be>/src/main/resources/db/migration bash tests/finance-db-oneshot-repro.sh
# Needs: docker, terraform (or TERRAFORM_BIN), jq, openssl, python3.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REPO="$(cd "$ROOT/../../../.." && pwd)"
TERRAFORM_BIN="${TERRAFORM_BIN:-terraform}"
FLYWAY_IMAGE="${FLYWAY_IMAGE:-flyway/flyway:12.4.0-alpine}" # Flyway version of finance-harness-be
: "${FINANCE_MIGRATIONS_DIR:?set it to the db/migration directory of finance-harness-be}"
MIGRATIONS="$(cd "$FINANCE_MIGRATIONS_DIR" && pwd)"

ID="findboneshot-$$"
WORK="$(mktemp -d)"
cleanup() {
  docker rm -f "$ID-pg" "$ID-ca" "$ID-slow" >/dev/null 2>&1 || true
  docker network rm "$ID" >/dev/null 2>&1 || true
  rm -rf "$WORK"
}
trap cleanup EXIT

# --- Render the task definition with an offline plan of a copy of this root.
mkdir -p "$WORK/repo/environments/dev/release"
cp -r "$REPO/modules" "$WORK/repo/modules"
cp -r "$ROOT" "$WORK/repo/environments/dev/release/platform"
TF="$WORK/repo/environments/dev/release/platform"
rm -rf "$TF/.terraform"
cat > "$TF/repro_override.tf" <<'HCL'
terraform {
  backend "local" {}
}
provider "aws" {
  allowed_account_ids         = null
  access_key                  = "offline"
  secret_key                  = "offline"
  skip_credentials_validation = true
  skip_requesting_account_id  = true
  skip_metadata_api_check     = true
}
HCL
python3 -I - "$TF" <<'PY'
import json, sys
acct = "123456789012"
arn = f"arn:aws:iam::{acct}"
kinds = ("publish", "deploy")
boundary = lambda w: {k: f"{arn}:policy/dev-boundary/ranikun-platform-dev-{w}-github-{k}" for k in kinds}
subject = lambda w: {k: f"repo:ranikun-labs@211108135/platform-services@1327477262:environment:dev-{w}-{k}" for k in kinds}
base = {
    "aws_account_id": acct, "aws_region": "us-east-1", "cluster_name": "dev-shared", "name_prefix": "ranikun-platform-dev",
    "github_oidc_provider_arn": f"{arn}:oidc-provider/token.actions.githubusercontent.com",
    "permissions_boundaries": {w: boundary(w) for w in ("gateway", "core")},
    "github_oidc_subjects": {w: subject(w) for w in ("gateway", "core")},
    "finance_db_oneshot_check_enabled": True,
}
check = {
    "db_host": "finance-db.local.test", "db_name": "app", "schema_name": "finance",
    "admin_secret_arn": f"arn:aws:secretsmanager:us-east-1:{acct}:secret:ranikun/dev/shared-db-admin-AbCdEf",
    "execution_role_arn": f"{arn}:role/ranikun-finance-dev-api-execution",
    "log_group_name": "/ecs/ranikun-finance-dev-api", "security_group_id": "sg-0123456789abcdef0",
}
json.dump({**base, "finance_db_oneshot_check": check}, open(f"{sys.argv[1]}/repro.tfvars.json", "w"))
PY
"$TERRAFORM_BIN" -chdir="$TF" init -input=false -no-color >/dev/null
AWS_EC2_METADATA_DISABLED=true "$TERRAFORM_BIN" -chdir="$TF" plan -input=false -no-color -refresh=false \
  -var-file=repro.tfvars.json -out=repro.plan >/dev/null
"$TERRAFORM_BIN" -chdir="$TF" show -json repro.plan > "$WORK/plan.json"
jq -er '.resource_changes[] | select(.address == "aws_ecs_task_definition.finance_db_oneshot[0]") | .change.after.container_definitions' \
  "$WORK/plan.json" | jq -e '.[0]' > "$WORK/container.json"
jq -r '.environment[] | "\(.name)=\(.value)"' "$WORK/container.json" > "$WORK/task.env"
IMAGE="$(jq -r .image "$WORK/container.json")"
SESSION_SQL="$(jq -r '.environment[] | select(.name == "SESSION_SQL") | .value' "$WORK/container.json")"
COMMAND="$(jq -r '.command[2]' "$WORK/container.json")"
echo "rendered: image=$IMAGE, finance resources to create:"
jq -r '.resource_changes[] | select(.change.actions == ["create"] and (.address | test("finance_"))) | "  " + .address' "$WORK/plan.json"

# --- TLS server and CA download stand-ins.
mkdir "$WORK/tls"
(
  cd "$WORK/tls"
  openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj "/CN=repro-ca" -keyout ca.key -out ca.pem
  openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj "/CN=other-ca" -keyout other.key -out other.pem
  openssl req -newkey rsa:2048 -nodes -subj "/CN=finance-db.local.test" -keyout server.key -out server.csr
  printf 'subjectAltName=DNS:finance-db.local.test,DNS:slow-db.local.test\n' > san
  openssl x509 -req -in server.csr -CA ca.pem -CAkey ca.key -CAcreateserial -days 1 -extfile san -out server.crt
) 2>/dev/null
chmod -R a+rX "$WORK/tls"; chmod 755 "$WORK"; chmod a+r "$WORK/tls/server.key"
SUPER_PW="$(openssl rand -hex 16)"; ADMIN_PW="$(openssl rand -hex 16)"
docker network create "$ID" >/dev/null
docker run -d --name "$ID-pg" --network "$ID" --network-alias finance-db.local.test --network-alias wrong-host.local.test \
  -e POSTGRES_PASSWORD="$SUPER_PW" -v "$WORK/tls:/tls:ro" "$IMAGE" sh -c \
  'cp /tls/server.* /var/lib/postgresql/ && chown postgres /var/lib/postgresql/server.* && chmod 600 /var/lib/postgresql/server.key
   exec docker-entrypoint.sh postgres -c ssl=on -c ssl_cert_file=/var/lib/postgresql/server.crt -c ssl_key_file=/var/lib/postgresql/server.key -c log_statement=all' >/dev/null
docker run -d --name "$ID-ca" --network "$ID" --network-alias ca -v "$WORK/tls:/tls:ro" "$IMAGE" sh -c \
  'serve() { while :; do { printf "HTTP/1.0 200 OK\r\nContent-Length: %s\r\n\r\n" "$(wc -c < "$2")"; cat "$2"; } | nc -l -p "$1" >/dev/null; done; }
   serve 8080 /tls/ca.pem & serve 8081 /tls/other.pem' >/dev/null

# Stand-in for a paused Aurora: accepts the TCP connection, then answers only after 15 seconds.
docker run -d --name "$ID-slow" --network "$ID" --network-alias slow-db.local.test "$IMAGE" sh -c \
  'while :; do nc -l -p 5432 -e sh -c "sleep 15; exec nc finance-db.local.test 5432"; done' >/dev/null

sql() { docker exec -i -e PGOPTIONS="-c client_min_messages=warning" "$ID-pg" psql -X -q -At -v ON_ERROR_STOP=1 -U postgres -d "$1" -c "$2"; }
# TCP only: the image's first-boot server listens on the socket alone.
for _ in $(seq 60); do docker exec "$ID-pg" pg_isready -q -h 127.0.0.1 -U postgres && break; sleep 1; done

# --- Databases with the real Flyway history.
flyway() { # $1 = database, rest = extra flags
  local db="$1"; shift
  docker run --rm --network "$ID" -e FLYWAY_PASSWORD="$ADMIN_PW" -v "$MIGRATIONS:/flyway/sql:ro" "$FLYWAY_IMAGE" \
    -url="jdbc:postgresql://finance-db.local.test:5432/$db" -user=dev_admin "$@" migrate >/dev/null
}
sql postgres "CREATE ROLE rds_superuser NOLOGIN"
sql postgres "GRANT pg_read_all_data, pg_write_all_data, pg_monitor TO rds_superuser WITH ADMIN OPTION"
# Sent as a SCRAM verifier made on the client side by psql, so the plain password is not in the server log of this test.
sql postgres "CREATE ROLE dev_admin LOGIN CREATEDB CREATEROLE IN ROLE rds_superuser"
docker exec -i "$ID-pg" sh -c 'cat > /tmp/pw' <<<"$ADMIN_PW"
docker exec "$ID-pg" sh -c '{ cat /tmp/pw /tmp/pw; } | psql -X -q -U postgres -c "\\password dev_admin" >/dev/null 2>&1; rm /tmp/pw'
sql postgres "CREATE DATABASE base OWNER dev_admin"
sql base "CREATE SCHEMA finance AUTHORIZATION dev_admin"
flyway base -defaultSchema=finance
sql postgres "CREATE DATABASE base_created OWNER dev_admin" # Flyway creates the schema itself: extra row without a version
flyway base_created -schemas=finance

# --- Cases.
FAILS=0; N=0
CA_URL=http://ca:8080/ca.pem; PASSWORD="$ADMIN_PW"; DBUSER=dev_admin; HOST=finance-db.local.test; RUN_SQL="$SESSION_SQL"
run_case() { # $1 = label, $2 = pass|fail, $3 = text the output must contain, $4 = base database, $5 = SQL before, $6 = SQL to undo role changes
  local label="$1" want="$2" text="$3" base="$4" before="${5:-}" undo="${6:-}" db rc out got=fail ok=MISMATCH start=$SECONDS
  N=$((N + 1)); db="case$N"
  sql postgres "CREATE DATABASE $db TEMPLATE $base OWNER dev_admin"
  [ -z "$before" ] || sql "$db" "$before" >/dev/null
  set +e
  out="$(docker run --rm --network "$ID" --env-file "$WORK/task.env" -e RDS_CA_URL="$CA_URL" -e PGDATABASE="$db" -e PGHOST="$HOST" \
    -e PGUSER="$DBUSER" -e PGPASSWORD="$PASSWORD" -e SESSION_SQL="$RUN_SQL" "$IMAGE" sh -c "$COMMAND" 2>&1)"
  rc=$?
  set -e
  [ -z "$undo" ] || sql "$db" "$undo" >/dev/null
  if [ "$rc" = 0 ] && grep -qx 'VERDICT=PASS' <<<"$out"; then got=pass; fi
  if [ "$got" = "$want" ] && grep -qF -- "$text" <<<"$out"; then
    if [ "$want" = pass ] || { [ "$rc" != 0 ] && grep -qx 'VERDICT=FAIL' <<<"$out"; }; then ok=OK; fi
  fi
  # Every run must name its target first and must never print a password.
  [ "$(head -n 1 <<<"$out")" = "TARGET host=$HOST db=$db schema=finance role=pg_read_all_data" ] || ok=MISMATCH
  if grep -qF -e "$ADMIN_PW" -e "$SUPER_PW" -e wrong-secret <<<"$out"; then ok=MISMATCH; fi
  LAST_SECONDS=$((SECONDS - start))
  [ "$ok" = OK ] || { FAILS=$((FAILS + 1)); printf '%s\n' "$out" | sed 's/^/    /'; }
  printf '%-52s want=%s got=%s rc=%s %s\n' "$label" "$want" "$got" "$rc" "$ok"
}
H=finance.flyway_schema_history
echo "== normal"
run_case "V1-V5 by Flyway"                           pass "5|5|882677658|t|PASS" base
run_case "V1-V5, schema created by Flyway"           pass "5|5|882677658|t|PASS" base_created
echo "== history differs"
run_case "checksum differs"                          fail "3|3|1|t|FAIL" base "UPDATE $H SET checksum=1 WHERE version='3'"
run_case "success=false"                             fail "|f|FAIL" base "UPDATE $H SET success=false WHERE version='5'"
run_case "V5 missing"                                fail "4|4|364885604|t|FAIL" base "DELETE FROM $H WHERE version='5'"
run_case "extra version V6"                          fail "6|6|1|t|FAIL" base "INSERT INTO $H SELECT 6,'6',description,type,script,1,installed_by,installed_on,1,true FROM $H WHERE version='5'"
run_case "duplicate version instead of V5"           fail "5|4|364885604|t|FAIL" base "UPDATE $H SET version='4', checksum=364885604 WHERE version='5'"
run_case "BASELINE row instead of V1"                fail "1|1||t|FAIL" base "UPDATE $H SET type='BASELINE', checksum=NULL WHERE version='1'"
run_case "repeatable (no version) row added"         fail "6||7|t|FAIL" base "INSERT INTO $H SELECT 6,NULL,'x','SQL','R__x.sql',7,installed_by,installed_on,1,true FROM $H WHERE version='1'"
run_case "only the schema row"                       fail "VERDICT=FAIL" base_created "DELETE FROM $H WHERE version IS NOT NULL"
run_case "empty history table"                       fail "VERDICT=FAIL" base "TRUNCATE $H"
echo "== look-alike operator in public"
# "text = varchar" has no exact match in pg_catalog, so an exact one in public would be used for the version comparison.
# This one says that version 9 is version 5. The history has 9 instead of 5, so an honest check must FAIL.
FAKE="CREATE FUNCTION public.fake_eq(text, varchar) RETURNS boolean LANGUAGE sql IMMUTABLE AS
  'SELECT \$1 OPERATOR(pg_catalog.=) \$2::text OR (\$1 OPERATOR(pg_catalog.=) ''5''::text AND \$2::text OPERATOR(pg_catalog.=) ''9''::text)';
  CREATE OPERATOR public.= (LEFTARG = text, RIGHTARG = varchar, FUNCTION = public.fake_eq)"
run_case "fake operator hides a wrong version"       fail "5|9|882677658|t|FAIL" base "UPDATE $H SET version='9' WHERE version='5'; $FAKE"
run_case "fake operator, correct history"            pass "5|5|882677658|t|PASS" base "$FAKE"
echo "== missing"
run_case "schema missing"                            fail "missing: the schema does not exist in this database" base "DROP SCHEMA finance CASCADE"
run_case "history table missing"                     fail "missing: flyway_schema_history does not exist in the schema" base "DROP TABLE $H"
echo "== role switch"
REFUSED='permission denied to set role "pg_read_all_data"'
run_case "switch refused: not a member"              fail "$REFUSED" base "REVOKE pg_read_all_data FROM rds_superuser" "GRANT pg_read_all_data TO rds_superuser WITH ADMIN OPTION"
run_case "switch refused: member without SET"        fail "$REFUSED" base "GRANT pg_read_all_data TO rds_superuser WITH SET FALSE" "GRANT pg_read_all_data TO rds_superuser WITH SET TRUE"
run_case "lowered role can write the table"          fail "gate: the lowered role can still write" base "GRANT INSERT ON $H TO PUBLIC"
DBUSER=postgres; PASSWORD="$SUPER_PW"
run_case "a real superuser is lowered too"           pass "5|5|882677658|t|PASS" base
DBUSER=dev_admin; PASSWORD="$ADMIN_PW"
echo "== writes added to the task's own SQL are refused"
for write in "INSERT INTO $H SELECT * FROM $H" "UPDATE $H SET success=true" "DROP TABLE $H" "CREATE ROLE intruder" "ALTER ROLE dev_admin PASSWORD NULL" "GRANT ALL ON $H TO PUBLIC"; do
  RUN_SQL="${SESSION_SQL%COMMIT;}$write; COMMIT;"
  run_case "read-only transaction: ${write%% *} ${write#* }" fail "in a read-only transaction" base
  # Second layer alone: a read-write transaction with the lowered role.
  RUN_SQL="START TRANSACTION READ WRITE; SET LOCAL ROLE pg_read_all_data; $write; COMMIT;"
  case "$write" in "DROP TABLE"*) why="must be owner of" ;; "GRANT"*) why="no privileges were granted" ;; *) why="permission denied" ;; esac
  run_case "lowered role alone: ${write%% *} ${write#* }" fail "$why" base
done
RUN_SQL="${SESSION_SQL/START TRANSACTION READ ONLY/START TRANSACTION READ WRITE}"
run_case "transaction made read-write"               fail "gate: the transaction is not read only" base
RUN_SQL="${SESSION_SQL/SET LOCAL ROLE pg_read_all_data; /}"
run_case "role switch removed"                       fail "gate: the session was not lowered" base
RUN_SQL="$SESSION_SQL"
echo "control: without both layers this admin can write (rolled back):"
docker run --rm --network "$ID" -e PGPASSWORD="$ADMIN_PW" "$IMAGE" psql -X -q -At -v ON_ERROR_STOP=1 -h finance-db.local.test -U dev_admin -d base \
  -c "BEGIN; UPDATE $H SET success=true; DROP TABLE $H; CREATE ROLE intruder; ROLLBACK; SELECT 'admin writes accepted'" || FAILS=$((FAILS + 1))
echo "== connection"
PASSWORD=wrong-secret
run_case "wrong password"                            fail "password authentication failed" base
PASSWORD="$ADMIN_PW"; CA_URL=http://ca:9/ca.pem
run_case "CA download fails"                         fail "wget:" base
CA_URL=http://ca:8081/ca.pem
run_case "server certificate from another CA"        fail "certificate verify failed" base
CA_URL=http://ca:8080/ca.pem; HOST=slow-db.local.test
run_case "DB answers after 15 seconds"               pass "5|5|882677658|t|PASS" base
[ "$LAST_SECONDS" -gt 10 ] || { echo "  expected more than 10s"; FAILS=$((FAILS + 1)); }

echo "== password outside the container output"
docker logs "$ID-pg" > "$WORK/server.log" 2>&1
for where in "$WORK/server.log" "$WORK/container.json" "$WORK/plan.json"; do
  if grep -qF "$ADMIN_PW" "$where"; then echo "$(basename "$where"): FOUND"; FAILS=$((FAILS + 1)); else echo "$(basename "$where"): not found"; fi
done
grep -qF "SET LOCAL ROLE pg_read_all_data" "$WORK/server.log" || { echo "server log does not record statements"; FAILS=$((FAILS + 1)); }

echo "cases: $N, mismatches: $FAILS"
[ "$FAILS" -eq 0 ]
