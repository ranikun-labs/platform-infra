# Single source of the withdrawal check grant (RPL-633). Two roots read it: the function role policy (modules/withdrawal-check) and the
# permissions boundary (environments/dev/release-boundaries). The boundary is the ceiling, so it must hold the same statements.
# Pure data: this module creates nothing.

variable "aws_region" {
  type    = string
  default = "ap-northeast-2"
}

variable "aws_account_id" {
  type = string
}

variable "function_name" {
  type    = string
  default = "dev-platform-withdrawal-check"
}

variable "account_status_table_name" {
  type    = string
  default = "dev-platform-account-status"
}

variable "document_hub_table_name" {
  type    = string
  default = "dev-platform-document-hub"
}
