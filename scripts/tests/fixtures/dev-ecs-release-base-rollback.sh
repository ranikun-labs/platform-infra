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
