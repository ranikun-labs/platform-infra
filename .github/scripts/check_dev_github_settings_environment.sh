#!/usr/bin/env bash
# Fail-closed check of the approval environment dev-github-settings, run before any plan or apply.
#
# Why: GitHub creates an environment on first use WITHOUT protection. Without this check, the first run could read the
# App secrets with no approval. Expected: required reviewers exist, deployment branches = custom policy with only "main",
# and admins cannot bypass.
#
# Limit: this checks the settings as the API returns them. It cannot prove who the reviewers are. Owner checks that.
# The check needs the App token (GITHUB_TOKEN has no environments/administration scope), so it runs right after the
# token step, inside the approval environment.
#
# Env: GH_TOKEN (App token, read access to environments), REPO (owner/name).
set -euo pipefail

: "${GH_TOKEN:?GH_TOKEN is required}"
: "${REPO:?REPO is required}"
env_name=dev-github-settings

settings=$(gh api "repos/${REPO}/environments/${env_name}") || {
  echo "Environment ${env_name} is missing or unreadable. Create it with protection rules first (see runbook)." >&2
  exit 1
}

jq -e '
  ([.protection_rules[]? | select(.type == "required_reviewers") | .reviewers | length] | add // 0) >= 1
  and (.deployment_branch_policy.custom_branch_policies == true)
  and (.can_admins_bypass == false)
' <<<"$settings" >/dev/null || {
  echo "Environment ${env_name} is not protected as required: need required reviewers, custom deployment branches, and can_admins_bypass=false." >&2
  exit 1
}

branches=$(gh api "repos/${REPO}/environments/${env_name}/deployment-branch-policies" --jq '[.branch_policies[].name]')
jq -e '. == ["main"]' <<<"$branches" >/dev/null || {
  echo "Environment ${env_name} deployment branches must be exactly [\"main\"]." >&2
  exit 1
}

echo "Environment ${env_name} protection verified (required reviewers, main only, no admin bypass)."
