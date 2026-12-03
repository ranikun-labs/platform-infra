set -Eeuo pipefail
[[ "$ACCOUNT" =~ ^[0-9]{12}$ && -n "$CLUSTER" && -n "$SERVICE" && -n "$CONTAINER" && -n "$FAMILY" && -n "$REPOSITORY" ]]
[[ "$IMAGE" == "${ACCOUNT}.dkr.ecr.${REGION}.amazonaws.com/${REPOSITORY}@sha256:"* && "${IMAGE##*@sha256:}" =~ ^[a-f0-9]{64}$ ]]
describe_service() {
  aws ecs describe-services --cluster "$CLUSTER" --services "$SERVICE" --output json
}
initial=$(describe_service)
jq -e --arg account "$ACCOUNT" --arg region "$REGION" '
  (.failures | length == 0) and (.services | length == 1) and
  (.services[0] | .status == "ACTIVE" and .desiredCount > 0 and
   (.serviceArn | startswith("arn:aws:ecs:" + $region + ":" + $account + ":service/")) and
   (.deployments | length == 1) and (.deployments[0].status == "PRIMARY") and
   (.deployments[0].rolloutState == "COMPLETED") and .runningCount == .desiredCount and .pendingCount == 0)
' <<<"$initial" >/dev/null
previous=$(jq -r '.services[0].taskDefinition' <<<"$initial")
desired=$(jq -r '.services[0].desiredCount' <<<"$initial")
task=$(aws ecs describe-task-definition --task-definition "$previous" --output json)
jq -e --arg family "$FAMILY" --arg container "$CONTAINER" --arg repository "${ACCOUNT}.dkr.ecr.${REGION}.amazonaws.com/${REPOSITORY}" '
  .taskDefinition.family == $family and
  ([.taskDefinition.containerDefinitions[] | select(.name == $container)] | length == 1) and
  ([.taskDefinition.containerDefinitions[] | select(.name == $container) | .image | split("@")[0] | split(":")[0]] == [$repository])
' <<<"$task" >/dev/null
# Gateway only: the previous revision is also the rollback target, so a Quick Tunnel there blocks both the
# release (no new revision copies it) and any restore to it. Structural checks, not substring checks: the app
# env SPRING_APPLICATION_JSON legitimately contains "-url" (CORS handler key). Accepts a describe-task-definition
# wrapper or a bare definition. Tests extract this exact filter from this file (scripts/tests).
# $app is the Gateway application container (--arg app). Every other container is a sidecar: deny rules apply to
# all, and the allow-list applies to every sidecar. Tokens: exact TUNNEL_TOKEN in secrets; TUNNEL_URL and
# TUNNEL_HELLO_WORLD in environment or secrets. Same rules as modules/gateway-quick-tunnel-rules.
quick_tunnel_filter='(.taskDefinition // .) | [(.containerDefinitions // [])[] | . as $c |
  ((($c.name // "") + " " + ($c.image // "")) | tostring) as $ni |
  ($c.command // []) as $cmd | ($c.entryPoint // []) as $ep |
  ($c.environment // []) as $env | ($c.secrets // []) as $sec |
  (
    ($ni | test("cloudflared-quick"; "i")) or
    ([$cmd[], $ep[] | tostring | test("(^|\\s)--?(url|hello-world)(=|\\s|$)"; "i")] | any) or
    ([($env + $sec)[] | (.name // "") | tostring | test("^TUNNEL_(URL|HELLO_WORLD)$"; "i")] | any) or
    (tostring | test("trycloudflare"; "i"))
  ) as $deny |
  (
    (($c.name // "") == $app) or
    (
      ($ep | length) == 0 and ($cmd | length) >= 3 and $cmd[0] == "tunnel" and
      $cmd[1] == "--no-autoupdate" and $cmd[-1] == "run" and
      ([$cmd[] | type == "string" and test("^\\S+$")] | all) and
      ($cmd[2:-1] as $opts | ($opts | length) % 2 == 0 and
        ([range(0; $opts | length) as $i |
          if $i % 2 == 0 then ($opts[$i] | IN("--loglevel", "--metrics", "--protocol"))
          else ($opts[$i] | type == "string" and test("^[A-Za-z0-9._:-]+$")) end] | all)) and
      ([$sec[] | (.name // "")] | any(. == "TUNNEL_TOKEN")) and
      ([$env[] | (.name // "") | tostring | test("^TUNNEL_TOKEN$"; "i")] | any | not)
    )
  ) as $allowed |
  ($deny | not) and $allowed
] | all'
if [[ "$WORKLOAD" == gateway ]]; then
  if ! jq -e --arg app "$CONTAINER" "$quick_tunnel_filter" <<<"$task" >/dev/null; then
    echo "Gateway release blocked: previous revision $previous carries a Quick Tunnel. Establish a quick-free COMPLETED baseline revision first (see docs/dev-ecs-runbook.md)." >&2
    exit 1
  fi
fi
# Database migrations must run separately; rolling back an image cannot reverse DDL.
if [[ "$WORKLOAD" != gateway ]]; then
  if ! jq -e --arg container "$CONTAINER" '
    [.taskDefinition.containerDefinitions[] | select(.name == $container) |
     (([.environment[]? | select(.name == "SPRING_FLYWAY_ENABLED" and .value == "false")] | length) == 1 and
      ([.environment[]? | select(.name == "SPRING_FLYWAY_ENABLED")] | length) == 1 and
      ([.secrets[]? | select(.name == "SPRING_FLYWAY_ENABLED")] | length) == 0)] == [true]
  ' <<<"$task" >/dev/null; then
    echo "Deploy blocked: active container must explicitly set SPRING_FLYWAY_ENABLED=false without a secret of the same name" >&2
    exit 1
  fi
fi
# Explicit RegisterTaskDefinition fields; server-generated metadata is never submitted.
jq --arg container "$CONTAINER" --arg image "$IMAGE" '
  .taskDefinition | {family, taskRoleArn, executionRoleArn, networkMode, containerDefinitions,
    volumes, placementConstraints, requiresCompatibilities, cpu, memory, pidMode, ipcMode,
    proxyConfiguration, inferenceAccelerators, ephemeralStorage, runtimePlatform, enableFaultInjection} |
  with_entries(select(.value != null)) |
  .containerDefinitions |= map(if .name == $container then .image = $image else . end)
' <<<"$task" > "$RUNNER_TEMP/task-definition.json"
if [[ "$WORKLOAD" == gateway ]]; then
  jq -e --arg app "$CONTAINER" "$quick_tunnel_filter" "$RUNNER_TEMP/task-definition.json" >/dev/null || { echo "Gateway release blocked: candidate definition carries a Quick Tunnel" >&2; exit 1; }
fi
candidate=$(aws ecs register-task-definition --cli-input-json "file://$RUNNER_TEMP/task-definition.json" --query 'taskDefinition.taskDefinitionArn' --output text)
[[ "$candidate" == "arn:aws:ecs:${REGION}:${ACCOUNT}:task-definition/${FAMILY}:"* ]]
# Recheck just before update to avoid overwriting a release that started meanwhile.
current=$(describe_service)
jq -e --arg previous "$previous" --argjson desired "$desired" '
  (.failures | length == 0) and (.services | length == 1) and
  (.services[0] | .taskDefinition == $previous and .desiredCount == $desired and
   (.deployments | length == 1) and .deployments[0].rolloutState == "COMPLETED")
' <<<"$current" >/dev/null
attempted=false
rollback() {
  code=$?
  trap - ERR
  if [[ "$attempted" == true ]]; then
    state=$(describe_service || true)
    if jq -e --arg candidate "$candidate" --argjson desired "$desired" '
      (.services | length == 1) and (.services[0] | .taskDefinition == $candidate and
       .desiredCount == $desired and any(.deployments[]; .status == "PRIMARY" and .taskDefinition == $candidate))
    ' <<<"$state" >/dev/null 2>&1; then
      echo "Release failed; restoring previous task definition $previous" >&2
      if aws ecs update-service --cluster "$CLUSTER" --service "$SERVICE" --task-definition "$previous" >/dev/null; then
        restored=false
        for ((j=0; j<60; j++)); do
          state=$(describe_service || true)
          if jq -e --arg previous "$previous" --argjson desired "$desired" '
            (.failures | length == 0) and (.services | length == 1) and
            (.services[0] | .taskDefinition == $previous and .desiredCount == $desired and
             (.deployments | length == 1) and .deployments[0].status == "PRIMARY" and
             .deployments[0].taskDefinition == $previous and .deployments[0].rolloutState == "COMPLETED" and
             .runningCount == $desired and .pendingCount == 0)
          ' <<<"$state" >/dev/null 2>&1; then
            restored=true
            echo "Rollback stabilized on $previous" >&2
            break
          fi
          sleep 10
        done
        [[ "$restored" == true ]] || echo "Rollback requested but did not stabilize within 10 minutes" >&2
      else
        echo "Rollback request failed" >&2
      fi
    else
      echo "Release failed; service changed externally, so rollback was skipped" >&2
    fi
  fi
  exit "$code"
}
trap rollback ERR
attempted=true
aws ecs update-service --cluster "$CLUSTER" --service "$SERVICE" --task-definition "$candidate" >/dev/null
for ((i=0; i<120; i++)); do
  state=$(describe_service)
  # ECS reads can briefly show the old revision after an accepted update.
  # Wait up to one minute only while the original stable deployment remains visible.
  if (( i < 6 )) && jq -e --arg previous "$previous" --argjson desired "$desired" '
    (.failures | length == 0) and (.services | length == 1) and
    (.services[0] | .taskDefinition == $previous and .desiredCount == $desired and
     (.deployments | length == 1) and .deployments[0].status == "PRIMARY" and
     .deployments[0].taskDefinition == $previous and .deployments[0].rolloutState == "COMPLETED")
  ' <<<"$state" >/dev/null; then
    sleep 10
    continue
  fi
  jq -e --arg candidate "$candidate" --argjson desired "$desired" '
    (.failures | length == 0) and (.services | length == 1) and
    (.services[0] | .taskDefinition == $candidate and .desiredCount == $desired and
     any(.deployments[]; .status == "PRIMARY" and .taskDefinition == $candidate and .rolloutState != "FAILED"))
  ' <<<"$state" >/dev/null
  if jq -e --arg candidate "$candidate" --argjson desired "$desired" '
    .services[0] | (.deployments | length == 1) and
    .deployments[0].status == "PRIMARY" and .deployments[0].taskDefinition == $candidate and
    .deployments[0].rolloutState == "COMPLETED" and .runningCount == $desired and .pendingCount == 0
  ' <<<"$state" >/dev/null; then
    echo "Deployment completed: $candidate"
    exit 0
  fi
  sleep 10
done
echo "Deployment timed out" >&2
false
