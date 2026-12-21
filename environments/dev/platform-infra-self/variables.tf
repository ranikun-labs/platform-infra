variable "stage" {
  description = "단계 스위치. 1: protect-main import + 기본 브랜치 import, 2: protect-dev 생성 + dev 브랜치 생성(main에서), 3: 기본 브랜치를 dev로 전환(dev 브랜치·protect-dev 존재가 선행 조건), 4(protect-develop import)는 별도 Owner 승인 전에는 허용하지 않는다. README 참고."
  type        = number
  default     = 1

  validation {
    condition     = contains([1, 2, 3], var.stage)
    error_message = "stage는 1, 2, 3만 허용한다. 4는 별도 Owner 승인 후 별도 PR로 연다."
  }
}

# dev 브랜치를 만들 main 커밋. #101 병합 후 Owner가 확인한 main HEAD를 넣는다. plan이 실제 main HEAD와 비교한다.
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

