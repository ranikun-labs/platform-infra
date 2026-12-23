#!/usr/bin/env bash
# Runs the Finance DB Flyway check for real against a throwaway PostgreSQL 16 (Docker, no AWS, no CI job).
# Nothing under test is retyped: `terraform plan` (offline, fake inputs) renders the task definition, and each case runs
# its image, its `sh -c` command and its environment (including SESSION_SQL) as they are. The Finance migrations are
# applied by the real Flyway, and the read-only user is created with the SQL block of ../README.md.
#
# Replaced locally (the only differences from the real task):
#   - RDS_CA_URL points to a local plain-HTTP server with a throwaway CA. The HTTPS download itself is not covered.
#     The DB connection still uses verify-full TLS against that CA.
#   - One case reaches the DB through a local relay that waits 15 seconds, like an Aurora cluster that is waking up.
#   - PGPASSWORD is a random local value instead of the SSM parameter. PGDATABASE is one database per case.
#
# Usage: FINANCE_MIGRATIONS_DIR=<finance-harness-be>/src/main/resources/db/migration bash tests/finance-db-gate-repro.sh
# Needs: docker, terraform (or TERRAFORM_BIN), jq, openssl, python3.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REPO="$(cd "$ROOT/../../../.." && pwd)"
TERRAFORM_BIN="${TERRAFORM_BIN:-terraform}"
FLYWAY_IMAGE="${FLYWAY_IMAGE:-flyway/flyway:12.4.0-alpine}" # Flyway version of finance-harness-be
: "${FINANCE_MIGRATIONS_DIR:?set it to the db/migration directory of finance-harness-be}"
MIGRATIONS="$(cd "$FINANCE_MIGRATIONS_DIR" && pwd)"

ID="findbgate-$$"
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
    "finance_db_readonly_check_enabled": True,
}
for schema in ("finance", "public"):
    check = {
        "vpc_id": "vpc-0123456789abcdef0", "vpc_cidr_ipv4": "10.0.0.0/16", "subnet_ids": ["subnet-0123456789abcdef0"],
        "db_security_group_id": "sg-0123456789abcdef0", "db_host": "finance-db.local.test", "db_name": "finance",
        "schema_name": schema, "db_password_parameter_name": "/dev/finance/db-check/password",
        "expected_db_user": "finance_readonly",
    }
    json.dump({**base, "finance_db_readonly_check": check}, open(f"{sys.argv[1]}/{schema}.tfvars.json", "w"))
PY
"$TERRAFORM_BIN" -chdir="$TF" init -input=false -no-color >/dev/null
for schema in finance public; do
  AWS_EC2_METADATA_DISABLED=true "$TERRAFORM_BIN" -chdir="$TF" plan -input=false -no-color -refresh=false \
    -var-file="$schema.tfvars.json" -out="$schema.plan" >/dev/null
  "$TERRAFORM_BIN" -chdir="$TF" show -json "$schema.plan" > "$WORK/$schema.plan.json"
  jq -er '.resource_changes[] | select(.address == "aws_ecs_task_definition.finance_db_check[0]") | .change.after.container_definitions' \
    "$WORK/$schema.plan.json" | jq -e '.[0]' > "$WORK/$schema.container.json"
  jq -r '.environment[] | "\(.name)=\(.value)"' "$WORK/$schema.container.json" > "$WORK/$schema.env"
done
IMAGE="$(jq -r .image "$WORK/finance.container.json")"
CREATED="$(jq '[.resource_changes[] | select(.change.actions == ["create"] and (.address | test("finance_")))] | length' "$WORK/finance.plan.json")"
echo "rendered: image=$IMAGE, finance resources to create=$CREATED"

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
ADMIN_PW="$(openssl rand -hex 16)"; READ_PW="$(openssl rand -hex 16)"
docker network create "$ID" >/dev/null
docker run -d --name "$ID-pg" --network "$ID" --network-alias finance-db.local.test --network-alias wrong-host.local.test \
  -e POSTGRES_PASSWORD="$ADMIN_PW" -v "$WORK/tls:/tls:ro" "$IMAGE" sh -c \
  'cp /tls/server.* /var/lib/postgresql/ && chown postgres /var/lib/postgresql/server.* && chmod 600 /var/lib/postgresql/server.key
   exec docker-entrypoint.sh postgres -c ssl=on -c ssl_cert_file=/var/lib/postgresql/server.crt -c ssl_key_file=/var/lib/postgresql/server.key' >/dev/null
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
    -url="jdbc:postgresql://finance-db.local.test:5432/$db" -user=postgres "$@" migrate >/dev/null
}
grant_readonly() { # $1 = database, $2 = schema: the README block with its placeholders filled in
  awk '/^# .*Finance DB Flyway/ {s=1} s && /^```sql/ {b=1; next} b && /^```/ {exit} b' "$ROOT/README.md" \
    | sed -e "s/<readonly_user>/finance_readonly/g" -e "s/<schema_name>/$2/g" > "$WORK/user.sql"
  [ "$(grep -c finance_readonly "$WORK/user.sql")" -ge 4 ] || { echo "README SQL block not found" >&2; exit 1; }
  # The role is cluster-wide, so it is created once and only granted afterwards.
  if [ "$(sql "$1" "SELECT count(*) FROM pg_roles WHERE rolname='finance_readonly'")" != 0 ]; then sed -i '/^CREATE ROLE/d' "$WORK/user.sql"; fi
  docker exec -i "$ID-pg" psql -X -q -v ON_ERROR_STOP=1 -U postgres -d "$1" < "$WORK/user.sql"
}
sql postgres "CREATE ROLE writer_role NOLOGIN"
sql postgres "CREATE DATABASE base"
sql base "CREATE SCHEMA finance"
flyway base -defaultSchema=finance
sql postgres "CREATE DATABASE base_public"
flyway base_public
sql postgres "CREATE DATABASE base_created" # Flyway creates the schema itself, which adds a row without a version
flyway base_created -schemas=finance
grant_readonly base finance; grant_readonly base_public public; grant_readonly base_created finance
sql postgres "ALTER ROLE finance_readonly PASSWORD '$READ_PW'"
echo "row written when Flyway creates the schema (rank|version|type|checksum|success):"
sql base_created "SELECT installed_rank, version, type, checksum, success FROM finance.flyway_schema_history WHERE version IS NULL"

# --- Cases.
FAILS=0; N=0
CA_URL=http://ca:8080/ca.pem; PASSWORD="$READ_PW"; EXTRA=(); HOST=finance-db.local.test; DBUSER=finance_readonly
run_case() { # $1 = label, $2 = pass|fail, $3 = text the output must contain, $4 = base database, $5 = SQL before, $6 = SQL to undo role changes
  local label="$1" want="$2" text="$3" base="$4" before="${5:-}" undo="${6:-}" db rc out got=fail ok=MISMATCH schema=finance start=$SECONDS
  N=$((N + 1)); db="case$N"
  [ "$base" != base_public ] || schema=public
  sql postgres "CREATE DATABASE $db TEMPLATE $base"
  [ -z "$before" ] || sql "$db" "${before//@DB@/$db}" >/dev/null
  set +e
  out="$(docker run --rm --network "$ID" --env-file "$WORK/$schema.env" -e RDS_CA_URL="$CA_URL" -e PGDATABASE="$db" \
    -e PGPASSWORD="$PASSWORD" "${EXTRA[@]}" "$IMAGE" sh -c "$(jq -r '.command[2]' "$WORK/$schema.container.json")" 2>&1)"
  rc=$?
  set -e
  [ -z "$undo" ] || sql "$db" "$undo" >/dev/null
  if [ "$rc" = 0 ] && grep -qx 'VERDICT=PASS' <<<"$out"; then got=pass; fi
  if [ "$got" = "$want" ] && grep -qF -- "$text" <<<"$out"; then
    if [ "$want" = pass ] || { [ "$rc" != 0 ] && grep -qx 'VERDICT=FAIL' <<<"$out"; }; then ok=OK; fi
  fi
  # Every run must name its target first and must never print the password.
  [ "$(head -n 1 <<<"$out")" = "TARGET host=$HOST db=$db schema=$schema user=$DBUSER" ] || ok=MISMATCH
  if grep -qF -- "$PASSWORD" <<<"$out" && [ "$PASSWORD" != wrong ]; then ok=MISMATCH; fi
  LAST_SECONDS=$((SECONDS - start))
  [ "$ok" = OK ] || { FAILS=$((FAILS + 1)); printf '%s\n' "$out" | sed 's/^/    /'; }
  printf '%-52s want=%s got=%s rc=%s %s\n' "$label" "$want" "$got" "$rc" "$ok"
}
H=finance.flyway_schema_history
run_case "V1-V5 by Flyway, schema finance"           pass "5|5|882677658|t|PASS" base
run_case "V1-V5 by Flyway, schema public"            pass "5|5|882677658|t|PASS" base_public
run_case "V1-V5, schema created by Flyway"           pass "5|5|882677658|t|PASS" base_created
run_case "checksum differs"                          fail "3|3|1|t|FAIL" base "UPDATE $H SET checksum=1 WHERE version='3'"
run_case "checksum NULL"                             fail "3|3||t|FAIL" base "UPDATE $H SET checksum=NULL WHERE version='3'"
run_case "success=false"                             fail "|f|FAIL" base "UPDATE $H SET success=false WHERE version='5'"
run_case "V5 missing"                                fail "4|4|364885604|t|FAIL" base "DELETE FROM $H WHERE version='5'"
run_case "extra version V6"                          fail "6|6|1|t|FAIL" base "INSERT INTO $H SELECT 6,'6',description,type,script,1,installed_by,installed_on,1,true FROM $H WHERE version='5'"
run_case "duplicate version, 6 rows"                 fail "6|4|364885604|t|FAIL" base "INSERT INTO $H SELECT 6,version,description,type,script,checksum,installed_by,installed_on,1,true FROM $H WHERE version='4'"
run_case "duplicate version instead of V5"           fail "5|4|364885604|t|FAIL" base "UPDATE $H SET version='4', checksum=364885604 WHERE version='5'"
run_case "BASELINE row instead of V1"                fail "1|1||t|FAIL" base "UPDATE $H SET type='BASELINE', checksum=NULL WHERE version='1'"
run_case "BASELINE row without version added"        fail "0|||t|FAIL" base "INSERT INTO $H SELECT 0,NULL,'x','BASELINE','x',NULL,installed_by,installed_on,1,true FROM $H WHERE version='1'"
run_case "repeatable (no version) row added"         fail "6||7|t|FAIL" base "INSERT INTO $H SELECT 6,NULL,'x','SQL','R__x.sql',7,installed_by,installed_on,1,true FROM $H WHERE version='1'"
run_case "schema row with success=false"             fail "0|||f|FAIL" base_created "UPDATE $H SET success=false WHERE version IS NULL"
run_case "schema row at another rank"                fail "9|||t|FAIL" base_created "UPDATE $H SET installed_rank=9 WHERE version IS NULL"
run_case "schema row but V5 missing"                 fail "4|4|364885604|t|FAIL" base_created "DELETE FROM $H WHERE version='5'"
run_case "only the schema row"                       fail "VERDICT=FAIL" base_created "DELETE FROM $H WHERE version IS NOT NULL"
run_case "empty history table"                       fail "VERDICT=FAIL" base "TRUNCATE $H"
run_case "history table missing"                     fail "does not exist" base "DROP TABLE $H"
run_case "schema missing"                            fail "does not exist" base "DROP SCHEMA finance CASCADE"
U=finance_readonly
W="gate: direct write privilege on a table or column in the schema"
run_case "INSERT on a table"                         fail "$W" base "GRANT INSERT ON finance.journals TO $U"
run_case "UPDATE on one column"                      fail "$W" base "GRANT UPDATE (type) ON finance.journals TO $U"
run_case "DELETE granted to PUBLIC"                  fail "$W" base "GRANT DELETE ON finance.journals TO PUBLIC"
run_case "TRUNCATE on the history table"             fail "$W" base "GRANT TRUNCATE ON $H TO $U"
run_case "owns the schema"                           fail "gate: session user owns the schema" base "ALTER SCHEMA finance OWNER TO $U"
run_case "owns a table"                              fail "gate: session user owns a table in the schema" base "ALTER TABLE finance.journals OWNER TO $U"
run_case "CREATE on the schema"                      fail "gate: CREATE privilege" base "GRANT CREATE ON SCHEMA finance TO $U"
run_case "CREATE on the schema through PUBLIC"       fail "gate: CREATE privilege" base_public "GRANT CREATE ON SCHEMA public TO PUBLIC"
run_case "CREATE on the database"                    fail "gate: CREATE privilege" base "GRANT CREATE ON DATABASE @DB@ TO $U"
run_case "role membership"                           fail "gate: session user has role membership" base "GRANT writer_role TO $U" "REVOKE writer_role FROM $U"
run_case "role membership without inherit"           fail "gate: session user has role membership" base "GRANT writer_role TO $U WITH INHERIT FALSE" "REVOKE writer_role FROM $U"
run_case "SUPERUSER"                                 fail "gate: privileged role attribute" base "ALTER ROLE $U SUPERUSER" "ALTER ROLE $U NOSUPERUSER"
run_case "CREATEROLE"                                fail "gate: privileged role attribute" base "ALTER ROLE $U CREATEROLE" "ALTER ROLE $U NOCREATEROLE"
run_case "CREATEDB"                                  fail "gate: privileged role attribute" base "ALTER ROLE $U CREATEDB" "ALTER ROLE $U NOCREATEDB"
run_case "no SELECT on the history table"            fail "gate: USAGE on the schema and SELECT" base "REVOKE SELECT ON $H FROM $U"
run_case "no USAGE on the schema"                    fail "gate: USAGE on the schema and SELECT" base "REVOKE USAGE ON SCHEMA finance FROM $U"
run_case "no CONNECT on the database"                fail "permission denied for database" base "REVOKE CONNECT ON DATABASE @DB@ FROM PUBLIC"
PASSWORD="$ADMIN_PW"; EXTRA=(-e PGUSER=postgres); DBUSER=postgres
run_case "another DB user"                           fail "gate: session user is not the expected" base
PASSWORD=wrong; EXTRA=(); DBUSER=finance_readonly
run_case "wrong password"                            fail "password authentication failed" base
PASSWORD="$READ_PW"; CA_URL=http://ca:9/ca.pem
run_case "CA download fails"                         fail "wget:" base
CA_URL=http://ca:8081/ca.pem
run_case "server certificate from another CA"        fail "certificate verify failed" base
CA_URL=http://ca:8080/ca.pem; EXTRA=(-e PGHOST=wrong-host.local.test); HOST=wrong-host.local.test
run_case "server certificate for another host"       fail "does not match host name" base
EXTRA=(-e PGHOST=slow-db.local.test); HOST=slow-db.local.test
run_case "DB answers after 15 seconds"               pass "5|5|882677658|t|PASS" base
echo "  took ${LAST_SECONDS}s"
[ "$LAST_SECONDS" -gt 10 ] || { echo "  expected more than 10s"; FAILS=$((FAILS + 1)); }

echo "cases: $N, mismatches: $FAILS"
[ "$FAILS" -eq 0 ]
