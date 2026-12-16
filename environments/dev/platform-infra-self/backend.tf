# state 키만 여기 둔다. 버킷·리전은 적지 않는다. Owner가 init 때 -backend-config로 넣는다(계정 ID를 저장소에 두지 않는다).
# lock은 S3 native lockfile(use_lockfile)로 같은 버킷의 "<키>.tflock" 객체를 쓴다. 다른 root와 키가 겹치지 않는다.
terraform {
  backend "s3" {
    key          = "dev/platform-infra-self/terraform.tfstate"
    encrypt      = true
    use_lockfile = true
  }
}
