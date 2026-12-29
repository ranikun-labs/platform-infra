# RPL-647: refuse invoke_web_alias for any product except document-hub. Counted only when the flag is on, so the plan of
# every other input has no extra resource. terraform_data is local to Terraform state and makes no AWS call.
resource "terraform_data" "invoke_web_alias_guard" {
  count = var.invoke_web_alias ? 1 : 0

  lifecycle {
    precondition {
      condition     = var.product == "document-hub"
      error_message = "invoke_web_alias may be true only for product document-hub (RPL-647)."
    }
  }
}
