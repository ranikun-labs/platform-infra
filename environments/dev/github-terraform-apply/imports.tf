# RPL-400: bring the live CloudFormation-created oh-my-ai deploy role under Terraform without recreating it.
# The first plan must show these 2 resources as "to import" with 0 to add, 0 to change, 0 to destroy for them.
# If it shows "will be created" or any change for them, STOP. Do not apply (README "oh-my-ai deploy role").
# Kept out of main.tf and omai-deploy-role.tf on purpose: .github/scripts/render_bootstrap_policies.py renders those files
# offline, and an import block would make that offline plan call AWS.

import {
  to = aws_iam_role.omai_deploy
  id = var.omai_deploy_role_name
}

import {
  to = aws_iam_role_policy.omai_deploy
  id = "${var.omai_deploy_role_name}:remote-harness-lambda-pilot-deploy"
}
