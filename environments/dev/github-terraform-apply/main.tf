# GitHub OIDC apply role for the DEV roots (dev/shared, dev/platform).
#
# Administrator bootstrap only: applied once by a human with its own state key. CI never applies this root.
#
# Owner 위험 수용(2026-12-03): DEV apply 역할 AdministratorAccess. 범위: main에서 Owner가 승인한 실행까지. 실행마다 dev-infra-apply Owner 승인으로
# 통제한다. PROD 전 최소 권한으로 복귀한다.
#
# Trust: only the protected GitHub environment dev-infra-apply of ranikun-labs/platform-infra (required reviewer and
# deployment branch main, configured in GitHub). The environment is the approval gate; the role does not re-check it.

# Trust values are locals so the outputs (and tests/trust.tftest.hcl) read the exact values the document uses.
locals {
  trust_audience = "sts.amazonaws.com"
  trust_subject  = var.github_subject
}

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
      values   = [local.trust_audience]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = [local.trust_subject]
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
