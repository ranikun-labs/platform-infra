# RPL-647 Owner gate: the document-hub web-alias invoke is in the boundary only when document_hub_invoke_web_alias is true.
# Mocked, plan only, no AWS call. The override_resource blocks mirror lambda_release.tftest.hcl (other products' policies are
# overridden so the whole root plans without import; they are test fixtures only).

mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012", arn = "arn:aws:sts::123456789012:assumed-role/test/test", id = "123456789012", user_id = "test" }
  }
}

variables {
  aws_account_id = "123456789012"
  aws_region     = "ap-northeast-2"
  # Test fixture only (required by the root, unrelated to the gate).
  db_cluster_identifier = "dev-shared-aurora"
}

run "hub_invoke_gate_off_keeps_the_hub_boundary_without_invoke" {
  command = plan
  override_resource {
    target = aws_iam_policy.publish["carelog"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-carelog-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["carelog"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-carelog-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["finance"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-finance-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["finance"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-finance-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["core"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-core-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["core"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-core-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["gateway"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-gateway-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["gateway"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-gateway-github-deploy"
    }
  }

  variables {
    lambda_release_boundaries_enabled = ["document-hub"]
    document_hub_invoke_web_alias     = false
  }

  assert {
    condition     = !strcontains(aws_iam_policy.lambda_release["document-hub"].policy, "lambda:InvokeFunction")
    error_message = "With the gate off the document-hub boundary must not contain lambda:InvokeFunction."
  }
}

run "hub_invoke_gate_on_adds_only_the_web_alias_to_the_hub_boundary" {
  command = plan
  override_resource {
    target = aws_iam_policy.publish["carelog"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-carelog-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["carelog"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-carelog-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["finance"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-finance-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["finance"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-finance-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["core"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-core-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["core"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-core-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["gateway"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-gateway-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["gateway"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-gateway-github-deploy"
    }
  }

  variables {
    lambda_release_boundaries_enabled = ["document-hub"]
    document_hub_invoke_web_alias     = true
  }

  assert {
    condition = (
      strcontains(aws_iam_policy.lambda_release["document-hub"].policy, "lambda:InvokeFunction") &&
      strcontains(aws_iam_policy.lambda_release["document-hub"].policy, "arn:aws:lambda:ap-northeast-2:123456789012:function:dev-platform-document-hub:web")
    )
    error_message = "With the gate on the document-hub boundary must carry the web-alias InvokeFunction."
  }
}

run "hub_invoke_gate_on_does_not_reach_the_identity_boundary" {
  command = plan
  override_resource {
    target = aws_iam_policy.publish["carelog"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-carelog-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["carelog"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-carelog-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["finance"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-finance-dev-api-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["finance"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-finance-dev-api-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["core"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-core-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["core"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-core-github-deploy"
    }
  }
  override_resource {
    target = aws_iam_policy.publish["gateway"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-gateway-github-publish"
    }
  }
  override_resource {
    target = aws_iam_policy.deploy["gateway"]
    values = {
      arn = "arn:aws:iam::123456789012:policy/dev-boundary/ranikun-platform-dev-gateway-github-deploy"
    }
  }

  variables {
    lambda_release_boundaries_enabled = ["identity"]
    release_route_targets = {
      identity = { api_id = "idapi0001", integration_ids = ["intid01"] }
    }
    document_hub_invoke_web_alias = true
  }

  assert {
    condition     = !strcontains(aws_iam_policy.lambda_release["identity"].policy, "lambda:InvokeFunction")
    error_message = "The document-hub gate must not add an invoke statement to the identity boundary."
  }
}
