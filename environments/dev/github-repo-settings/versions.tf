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

# 인증은 단기 토큰(token)으로 한다. 장기 App 개인키(PEM)는 이 루트에 들어가지 않는다.
provider "github" {
  owner = "ranikun-labs"
  token = var.github_token
}
