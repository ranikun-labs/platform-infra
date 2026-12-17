variable "stage" {
  description = "단계 스위치. 1: protect-main import + 기본 브랜치 import, 2: protect-dev 생성 + dev 브랜치 생성(main에서), 3·4(기본 브랜치 전환, protect-develop import)는 별도 Owner 승인 전에는 허용하지 않는다. README 참고."
  type        = number
  default     = 1

  validation {
    condition     = contains([1, 2], var.stage)
    error_message = "stage는 1 또는 2만 허용한다. 3·4는 별도 Owner 승인 후 별도 PR로 연다."
  }
}

# dev 브랜치를 만들 main 커밋. stage 2 plan·apply 직전에 main HEAD를 읽어 넣는다(#99 병합 확인 후).
# null이면 stage 2에서 precondition이 막는다. SHA를 고정해 apply 시점의 main 변동이 dev 시작점을 바꾸지 못하게 한다.
variable "dev_source_sha" {
  description = "dev 브랜치를 만들 main 커밋 SHA(40자리 소문자 16진수). stage 2 apply 직전 main HEAD를 기록해 넣는다."
  type        = string
  default     = null

  validation {
    condition     = var.dev_source_sha == null || can(regex("^[0-9a-f]{40}$", var.dev_source_sha))
    error_message = "dev_source_sha는 40자리 소문자 16진수 커밋 SHA여야 한다."
  }
}

# Owner가 확정한 dev 시작점 SHA. 기본값은 기존 승인값(#99 병합 커밋 8676047)이며 Owner 결정 없이 바꾸지 않는다.
# 시작점을 #101 병합 이후 main HEAD로 바꾸려면 Owner 확정 후 -var로 넣는다(README 참고).
variable "approved_dev_source_sha" {
  description = "Owner가 확정한 dev 시작점 SHA. dev_source_sha는 이 값과 같아야 한다."
  type        = string
  default     = "8676047c33e479b84749fa39d384a1ef13e39540"

  validation {
    condition     = can(regex("^[0-9a-f]{40}$", var.approved_dev_source_sha))
    error_message = "approved_dev_source_sha는 40자리 소문자 16진수 커밋 SHA여야 한다."
  }
}
