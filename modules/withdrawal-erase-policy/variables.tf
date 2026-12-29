# Single source of the withdrawn-document erase grant (RPL-633). Two roots read it: the function role policy (modules/withdrawal-erase)
# and the permissions ceiling (environments/dev/release-boundaries/withdrawal-erase-boundary.tf). Pure data: creates nothing.

variable "aws_region" {
  type    = string
  default = "ap-northeast-2"
}

variable "aws_account_id" {
  type = string
}

variable "function_name" {
  type    = string
  default = "dev-platform-withdrawal-hub-erase"
}

variable "account_status_table_name" {
  type    = string
  default = "dev-platform-account-status"
}

variable "document_hub_table_name" {
  type    = string
  default = "dev-platform-document-hub"
}

# true (default) gives the full execute set: the ceiling uses it. The function role passes true only when mode is execute.
variable "write_enabled" {
  type    = bool
  default = true
}
