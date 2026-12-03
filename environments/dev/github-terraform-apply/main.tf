# GitHub OIDC apply role for the DEV roots (dev/shared, dev/platform).
#
# Administrator bootstrap only: applied once by a human with its own state key. CI never applies this root.
#
# Owner risk acceptance (2026-12-03): DEV apply role has AdministratorAccess. Each run is controlled by the
# dev-infra-apply environment (Owner approval). Return to least privilege before PROD.
#
# Trust: only the protected GitHub environment dev-infra-apply of ranikun-labs/platform-infra (required reviewer and
# deployment branch main, configured in GitHub). The environment is the approval gate; the role does not re-check it.

data "aws_iam_policy_document" "trust" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [var.github_oidc_provider_arn]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = [var.github_subject]
    }
  }
}

resource "aws_iam_role" "apply" {
  name                 = var.apply_role_name
  assume_role_policy   = data.aws_iam_policy_document.trust.json
  max_session_duration = 3600
  tags                 = { Owner = "shared", ManagedBy = "terraform-bootstrap" }
}

# Owner risk acceptance (2026-12-03): AdministratorAccess for DEV. Revert to least privilege before PROD.
resource "aws_iam_role_policy_attachment" "apply_administrator" {
  role       = aws_iam_role.apply.name
  policy_arn = "arn:aws:iam::aws:policy/AdministratorAccess"
}
