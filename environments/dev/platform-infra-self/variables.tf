variable "stage" {
  description = "단계 스위치. 1: protect-main import + 기본 브랜치 import, 2: protect-dev 생성, 3: 기본 브랜치 dev, 4: protect-develop import(삭제는 별도 PR). README 참고."
  type        = number
  default     = 1

  validation {
    condition     = contains([1, 2, 3, 4], var.stage)
    error_message = "stage는 1, 2, 3, 4 중 하나여야 한다."
  }
}
