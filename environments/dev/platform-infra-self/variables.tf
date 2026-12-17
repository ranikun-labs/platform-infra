variable "stage" {
  description = "단계 스위치. 1: protect-main import + 기본 브랜치 import, 2: protect-dev 생성 + dev 브랜치 생성(main에서), 3: 기본 브랜치 dev, 4: protect-develop import(삭제는 별도 PR). README 참고."
  type        = number
  default     = 1

  validation {
    condition     = contains([1, 2, 3, 4], var.stage)
    error_message = "stage는 1, 2, 3, 4 중 하나여야 한다."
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
