# 모듈은 provider 설정을 갖지 않는다. 인증·owner는 호출 루트(environments/dev/github-repo-settings)가 정한다.
terraform {
  required_version = ">= 1.10.0"

  required_providers {
    github = {
      source  = "integrations/github"
      version = "6.13.0"
    }
  }
}
