# GitHub OIDC apply role for the DEV roots (dev/shared, dev/platform).
#
# Administrator bootstrap only: applied once by a human with its own state key. CI never applies this root, and this
# root's state key is outside the apply role's S3 grant, so the role cannot change its own trust or policies.
#
# Trust: only the protected GitHub environment dev-infra-apply of ranikun-labs/platform-infra (required reviewer and
# deployment branch main, configured in GitHub). The environment is the approval gate; the role does not re-check it.
#
# Permissions are split into two inline policies (IAM inline quota 10,240 characters each):
#   * apply_services: state access for the two DEV roots, read-only Describe/List/Get, and create/update/delete for the
#     service types the DEV roots use. Most mutating actions cannot be limited to ARNs before creation, so they are
#     limited to region ap-northeast-2 and, where ARNs are known in advance, to the ranikun-dev-* / dev-shared* names.
#   * apply_iam: IAM role writes limited to ranikun-dev-* roles and to the approved permissions boundaries, plus
#     explicit denies for the apply role itself, the boundary policies, the state bucket outside the two keys, and
#     policy writes.
# What remains admin-level, and why, is listed in README.md.

locals {
  state_bucket   = "ranikun-dev-tfstate-${var.aws_account_id}"
  state_arn      = "arn:aws:s3:::${local.state_bucket}"
  region         = var.aws_region
  acct           = var.aws_account_id
  apply_role_arn = "arn:aws:iam::${local.acct}:role/${var.apply_role_name}"
  dev_prefix     = "ranikun-dev"
  shared_prefix  = "dev-shared"
  state_prefixes = ["dev/shared/*", "dev/platform/*"]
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

# ---- Policy 1: services. State, read-only, and service mutations scoped to region and DEV names.
data "aws_iam_policy_document" "apply_services" {
  statement {
    sid       = "StateObjectsForDevRoots"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = [for p in local.state_prefixes : "${local.state_arn}/${p}"]
  }
  statement {
    sid       = "StateListForDevRoots"
    actions   = ["s3:ListBucket"]
    resources = [local.state_arn]
    condition {
      test     = "StringLike"
      variable = "s3:prefix"
      values   = local.state_prefixes
    }
  }
  statement {
    sid       = "StateBucketLocation"
    actions   = ["s3:GetBucketLocation"]
    resources = [local.state_arn]
  }

  # Refresh and plan need read access across every resource type the two roots manage.
  statement {
    sid = "ReadOnlyInRegion"
    actions = [
      "ec2:Describe*",
      "rds:Describe*",
      "rds:ListTagsForResource",
      "elasticache:Describe*",
      "elasticache:ListTagsForResource",
      "ecs:Describe*",
      "ecs:List*",
      "elasticloadbalancing:Describe*",
      "servicediscovery:Get*",
      "servicediscovery:List*",
      "sqs:GetQueueAttributes",
      "sqs:GetQueueUrl",
      "sqs:ListQueues",
      "sqs:ListQueueTags",
      "cloudwatch:Describe*",
      "cloudwatch:Get*",
      "cloudwatch:ListTagsForResource",
      "logs:Describe*",
      "logs:ListTagsForResource",
      "logs:ListTagsLogGroup",
      "application-autoscaling:Describe*",
      "application-autoscaling:ListTagsForResource",
      "tag:GetResources",
    ]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = [local.region]
    }
  }

  # VPC, subnets, routes, gateways, NAT, EIP, security groups. Creation has no ARN before it exists: region-scoped only.
  statement {
    sid = "NetworkMutationsInRegion"
    actions = [
      "ec2:CreateVpc", "ec2:DeleteVpc", "ec2:ModifyVpcAttribute",
      "ec2:CreateSubnet", "ec2:DeleteSubnet", "ec2:ModifySubnetAttribute",
      "ec2:CreateRouteTable", "ec2:DeleteRouteTable", "ec2:AssociateRouteTable", "ec2:DisassociateRouteTable",
      "ec2:CreateRoute", "ec2:DeleteRoute", "ec2:ReplaceRoute",
      "ec2:CreateInternetGateway", "ec2:AttachInternetGateway", "ec2:DetachInternetGateway", "ec2:DeleteInternetGateway",
      "ec2:CreateNatGateway", "ec2:DeleteNatGateway",
      "ec2:AllocateAddress", "ec2:ReleaseAddress", "ec2:AssociateAddress", "ec2:DisassociateAddress",
      "ec2:CreateSecurityGroup", "ec2:DeleteSecurityGroup",
      "ec2:AuthorizeSecurityGroupIngress", "ec2:AuthorizeSecurityGroupEgress",
      "ec2:RevokeSecurityGroupIngress", "ec2:RevokeSecurityGroupEgress",
      "ec2:ModifySecurityGroupRules", "ec2:UpdateSecurityGroupRuleDescriptionsIngress",
      "ec2:UpdateSecurityGroupRuleDescriptionsEgress",
      "ec2:CreateTags", "ec2:DeleteTags",
    ]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = [local.region]
    }
  }

  # Aurora cluster, instances, subnet group, and parameter groups named dev-shared*.
  statement {
    sid = "AuroraDevSharedNames"
    actions = [
      "rds:CreateDBCluster", "rds:ModifyDBCluster", "rds:DeleteDBCluster",
      "rds:CreateDBInstance", "rds:ModifyDBInstance", "rds:DeleteDBInstance", "rds:RebootDBInstance",
      "rds:CreateDBSubnetGroup", "rds:ModifyDBSubnetGroup", "rds:DeleteDBSubnetGroup",
      "rds:CreateDBClusterParameterGroup", "rds:ModifyDBClusterParameterGroup",
      "rds:DeleteDBClusterParameterGroup", "rds:ResetDBClusterParameterGroup",
      "rds:CreateDBClusterSnapshot", "rds:DeleteDBClusterSnapshot",
      "rds:AddTagsToResource", "rds:RemoveTagsFromResource",
    ]
    resources = [
      "arn:aws:rds:${local.region}:${local.acct}:cluster:${local.shared_prefix}*",
      "arn:aws:rds:${local.region}:${local.acct}:db:${local.shared_prefix}*",
      "arn:aws:rds:${local.region}:${local.acct}:subgrp:${local.shared_prefix}*",
      "arn:aws:rds:${local.region}:${local.acct}:cluster-pg:${local.shared_prefix}*",
      "arn:aws:rds:${local.region}:${local.acct}:cluster-snapshot:${local.shared_prefix}*",
    ]
  }

  statement {
    sid = "ValkeyDevSharedNames"
    actions = [
      "elasticache:CreateReplicationGroup", "elasticache:ModifyReplicationGroup", "elasticache:DeleteReplicationGroup",
      "elasticache:CreateCacheSubnetGroup", "elasticache:ModifyCacheSubnetGroup", "elasticache:DeleteCacheSubnetGroup",
      "elasticache:AddTagsToResource", "elasticache:RemoveTagsFromResource",
    ]
    resources = [
      "arn:aws:elasticache:${local.region}:${local.acct}:replicationgroup:${local.shared_prefix}*",
      "arn:aws:elasticache:${local.region}:${local.acct}:subnetgroup:${local.shared_prefix}*",
    ]
  }

  # ECS cluster dev-shared; services and task definitions named ranikun-dev-*.
  statement {
    sid = "EcsClusterAndServices"
    actions = [
      "ecs:CreateCluster", "ecs:UpdateCluster", "ecs:UpdateClusterSettings", "ecs:DeleteCluster",
      "ecs:PutClusterCapacityProviders",
    ]
    resources = ["arn:aws:ecs:${local.region}:${local.acct}:cluster/${local.shared_prefix}"]
  }
  statement {
    sid = "EcsServicesDev"
    actions = [
      "ecs:CreateService", "ecs:UpdateService", "ecs:DeleteService",
      "ecs:TagResource", "ecs:UntagResource",
    ]
    resources = ["arn:aws:ecs:${local.region}:${local.acct}:service/*/${local.dev_prefix}-*"]
  }
  statement {
    sid       = "EcsTaskDefinitionsDev"
    actions   = ["ecs:RegisterTaskDefinition", "ecs:DeregisterTaskDefinition", "ecs:TagResource", "ecs:UntagResource"]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = [local.region]
    }
  }

  # Load balancer and target groups: ARNs do not exist before creation, so region-scoped.
  statement {
    sid = "LoadBalancersInRegion"
    actions = [
      "elasticloadbalancing:CreateLoadBalancer", "elasticloadbalancing:DeleteLoadBalancer",
      "elasticloadbalancing:ModifyLoadBalancerAttributes", "elasticloadbalancing:SetSecurityGroups",
      "elasticloadbalancing:SetSubnets", "elasticloadbalancing:SetIpAddressType",
      "elasticloadbalancing:CreateTargetGroup", "elasticloadbalancing:DeleteTargetGroup",
      "elasticloadbalancing:ModifyTargetGroup", "elasticloadbalancing:ModifyTargetGroupAttributes",
      "elasticloadbalancing:RegisterTargets", "elasticloadbalancing:DeregisterTargets",
      "elasticloadbalancing:CreateListener", "elasticloadbalancing:DeleteListener", "elasticloadbalancing:ModifyListener",
      "elasticloadbalancing:AddListenerCertificates", "elasticloadbalancing:RemoveListenerCertificates",
      "elasticloadbalancing:AddTags", "elasticloadbalancing:RemoveTags",
    ]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = [local.region]
    }
  }

  # Cloud Map: private DNS namespace for shared, services for ranikun-dev-*. Route 53 hosted-zone writes are needed
  # by the namespace itself (see apply_iam for the explicit scope note in README.md).
  statement {
    sid = "CloudMapInRegion"
    actions = [
      "servicediscovery:CreatePrivateDnsNamespace", "servicediscovery:DeleteNamespace",
      "servicediscovery:CreateService", "servicediscovery:UpdateService", "servicediscovery:DeleteService",
      "servicediscovery:TagResource", "servicediscovery:UntagResource",
    ]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = [local.region]
    }
  }

  statement {
    sid = "SqsDevNames"
    actions = [
      "sqs:CreateQueue", "sqs:DeleteQueue", "sqs:SetQueueAttributes", "sqs:TagQueue", "sqs:UntagQueue",
    ]
    resources = ["arn:aws:sqs:${local.region}:${local.acct}:${local.dev_prefix}-*"]
  }

  statement {
    sid = "AlarmsDevNames"
    actions = [
      "cloudwatch:PutMetricAlarm", "cloudwatch:DeleteAlarms", "cloudwatch:TagResource", "cloudwatch:UntagResource",
      "cloudwatch:EnableAlarmActions", "cloudwatch:DisableAlarmActions",
    ]
    resources = [
      "arn:aws:cloudwatch:${local.region}:${local.acct}:alarm:${local.dev_prefix}-*",
      "arn:aws:cloudwatch:${local.region}:${local.acct}:alarm:${local.shared_prefix}*",
    ]
  }

  statement {
    sid = "LogGroupsDevNames"
    actions = [
      "logs:CreateLogGroup", "logs:DeleteLogGroup", "logs:PutRetentionPolicy", "logs:DeleteRetentionPolicy",
      "logs:TagResource", "logs:UntagResource", "logs:TagLogGroup", "logs:UntagLogGroup",
      "logs:PutMetricFilter", "logs:DeleteMetricFilter",
    ]
    resources = [
      "arn:aws:logs:${local.region}:${local.acct}:log-group:/ecs/${local.dev_prefix}-*",
      "arn:aws:logs:${local.region}:${local.acct}:log-group:/ecs/${local.dev_prefix}-*:*",
      "arn:aws:logs:${local.region}:${local.acct}:log-group:/ecs/${local.shared_prefix}*",
      "arn:aws:logs:${local.region}:${local.acct}:log-group:/ecs/${local.shared_prefix}*:*",
    ]
  }

  # Service auto scaling targets are ECS services; ARNs are validated by the service API, so region-scoped.
  statement {
    sid = "AutoScalingInRegion"
    actions = [
      "application-autoscaling:RegisterScalableTarget", "application-autoscaling:DeregisterScalableTarget",
      "application-autoscaling:PutScalingPolicy", "application-autoscaling:DeleteScalingPolicy",
      "application-autoscaling:TagResource", "application-autoscaling:UntagResource",
    ]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = [local.region]
    }
  }
}

# ---- Policy 2: IAM, with the explicit denies that keep the apply role from widening itself.
data "aws_iam_policy_document" "apply_iam" {
  statement {
    sid = "IamReadOnly"
    actions = [
      "iam:GetRole", "iam:ListRolePolicies", "iam:GetRolePolicy", "iam:ListAttachedRolePolicies",
      "iam:GetPolicy", "iam:GetPolicyVersion", "iam:ListRoles",
    ]
    resources = ["*"]
  }

  # ECS task and execution roles created by the ecs-service module: ranikun-dev-* names only.
  statement {
    sid       = "CreateDevRolesWithApprovedBoundary"
    actions   = ["iam:CreateRole", "iam:PutRolePermissionsBoundary"]
    resources = ["arn:aws:iam::${local.acct}:role/${local.dev_prefix}-*"]
    condition {
      test     = "StringEquals"
      variable = "iam:PermissionsBoundary"
      values   = var.iam_permissions_boundary_arns
    }
  }
  statement {
    sid = "ManageExistingDevRoles"
    actions = [
      "iam:DeleteRole", "iam:UpdateRole", "iam:UpdateAssumeRolePolicy", "iam:TagRole", "iam:UntagRole",
      "iam:PutRolePolicy", "iam:DeleteRolePolicy",
    ]
    resources = ["arn:aws:iam::${local.acct}:role/${local.dev_prefix}-*"]
  }
  statement {
    sid       = "PassDevRolesToEcsTasks"
    actions   = ["iam:PassRole"]
    resources = ["arn:aws:iam::${local.acct}:role/${local.dev_prefix}-*"]
    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["ecs-tasks.amazonaws.com"]
    }
  }
  statement {
    sid       = "ServiceLinkedRolesForDevServices"
    actions   = ["iam:CreateServiceLinkedRole"]
    resources = ["arn:aws:iam::${local.acct}:role/aws-service-role/*"]
    condition {
      test     = "StringEquals"
      variable = "iam:AWSServiceName"
      values = [
        "ecs.amazonaws.com",
        "elasticloadbalancing.amazonaws.com",
        "rds.amazonaws.com",
        "elasticache.amazonaws.com",
        "ecs.application-autoscaling.amazonaws.com",
      ]
    }
  }

  # Route 53 is required by the Cloud Map private DNS namespace. Not limited by name; see README.md.
  statement {
    sid = "Route53ForCloudMapNamespace"
    actions = [
      "route53:CreateHostedZone", "route53:DeleteHostedZone", "route53:GetHostedZone",
      "route53:ListHostedZonesByName", "route53:ChangeResourceRecordSets", "route53:ListResourceRecordSets",
      "route53:GetChange", "route53:ChangeTagsForResource", "route53:ListTagsForResource",
    ]
    resources = ["*"]
  }

  # Denies: the apply role cannot change itself, its boundaries, the OIDC provider, or customer-managed policies,
  # and cannot write the state bucket outside the two DEV root keys.
  statement {
    sid       = "DenyIamOnSelfBoundariesAndProvider"
    effect    = "Deny"
    actions   = ["iam:*"]
    resources = [local.apply_role_arn, "arn:aws:iam::${local.acct}:policy/dev-boundary/*", "arn:aws:iam::${local.acct}:oidc-provider/*"]
  }
  statement {
    sid       = "DenyCustomerPolicyWrites"
    effect    = "Deny"
    actions   = ["iam:CreatePolicy", "iam:CreatePolicyVersion", "iam:DeletePolicy", "iam:DeletePolicyVersion", "iam:SetDefaultPolicyVersion"]
    resources = ["*"]
  }
  statement {
    sid         = "DenyStateBucketAdministration"
    effect      = "Deny"
    not_actions = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject", "s3:ListBucket", "s3:GetBucketLocation"]
    resources   = [local.state_arn, "${local.state_arn}/*"]
  }
}

resource "aws_iam_role_policy" "apply_services" {
  name   = "dev-terraform-services"
  role   = aws_iam_role.apply.id
  policy = data.aws_iam_policy_document.apply_services.json
}

resource "aws_iam_role_policy" "apply_iam" {
  name   = "dev-terraform-iam"
  role   = aws_iam_role.apply.id
  policy = data.aws_iam_policy_document.apply_iam.json
}
