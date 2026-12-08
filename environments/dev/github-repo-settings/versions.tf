terraform {
  required_version = ">= 1.10.0"

  required_providers {
    github = {
      source  = "integrations/github"
      version = "6.13.0"
    }
  }

  # 기존 DEV state 버킷을 쓰고 키만 새로 준다. 버킷 이름은 CI가 init 시 -backend-config로 넣는다.
  backend "s3" {
    key          = "dev/github-repo-settings/terraform.tfstate"
    encrypt      = true
    use_lockfile = true
  }
}

# GitHub App 인증. 값은 변수로 받고, CI는 GitHub Secrets/Variables에서 TF_VAR_*로 주입한다.
# 코드에는 실제 값이 없다.
provider "github" {
  owner = "ranikun-labs"

  app_auth {
    id              = var.github_app_id
    installation_id = var.github_app_installation_id
    pem_file        = var.github_app_pem_file
  }
}
