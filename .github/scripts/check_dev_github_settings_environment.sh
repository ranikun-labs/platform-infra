#!/usr/bin/env bash
# Fail-closed check of the approval environment dev-github-settings, run before any plan or apply.
#
# Why: GitHub creates an environment on first use WITHOUT protection. Without this check, the first run could read the
# App secrets with no approval. Expected (solo-owner contract, RPL-402): at least one required reviewer (the Owner),
# deployment branches = custom policy with only "main", and admins cannot bypass.
# prevent_self_review is NOT checked: with one human (Owner is the only reviewer), self-review must be allowed or no
# approval is possible. The safety boundary is who can approve, not self-review. See the runbook, "왜 self-review를 끄나".
#
# Limit: this checks the settings as the API returns them. It cannot prove who the reviewers are. Owner checks that.
#
# Token: the check only READS the environment settings of platform-infra. The target design runs it with github.token
# (GITHUB_TOKEN) BEFORE the App token is minted, because the App is installed only on the 5 target repos, not here.
# Read access to this public repo via GITHUB_TOKEN is expected, NOT yet verified (UNKNOWN until the first real run).
# If the read is refused, the API call fails and this script exits non-zero (fail-closed). No repo-admin permission
# is needed for the read.
#
# Env: GH_TOKEN (token with read access to platform-infra environments; GITHUB_TOKEN expected), REPO (owner/name).
set -euo pipefail

: "${GH_TOKEN:?GH_TOKEN is required}"
: "${REPO:?REPO is required}"
env_name=dev-github-settings

settings=$(gh api "repos/${REPO}/environments/${env_name}") || {
  echo "Environment ${env_name} is missing or unreadable. Create it with protection rules first (see runbook)." >&2
  exit 1
}

# Reviewer rule: at least one required_reviewers rule with at least one reviewer. prevent_self_review is not checked.
# Branch policy: exactly one branch-type policy named main (a tag-type policy named main does not count).
jq -e '
  ([.protection_rules[]? | select(.type == "required_reviewers")
    | .reviewers | length] | add // 0) >= 1
  and (.deployment_branch_policy.custom_branch_policies == true)
  and (.can_admins_bypass == false)
' <<<"$settings" >/dev/null || {
  echo "Environment ${env_name} is not protected as required: need at least one required reviewer, custom deployment branches, and can_admins_bypass=false." >&2
  exit 1
}

branches=$(gh api "repos/${REPO}/environments/${env_name}/deployment-branch-policies" --jq '[.branch_policies[] | {name, type}]')
jq -e '. == [{"name":"main","type":"branch"}]' <<<"$branches" >/dev/null || {
  echo "Environment ${env_name} deployment branches must be exactly one branch policy named \"main\"." >&2
  exit 1
}

echo "Environment ${env_name} protection verified (required reviewers, main only, no admin bypass)."
