# 토큰은 코드·tfvars에 두지 않는다. 실행 환경의 GITHUB_TOKEN(Owner가 `gh auth token`으로 넣는다)을 provider가 읽는다.
provider "github" {
  owner = "ranikun-labs"
}
