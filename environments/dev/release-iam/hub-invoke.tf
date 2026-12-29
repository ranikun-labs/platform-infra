# RPL-647: web-alias invoke for the document hub's post-switch 401 check. Default false (Owner gate). The permissions boundary
# (environments/dev/release-boundaries) has its own input with the same name; it is NOT set here, so a true value in this root
# alone is blocked by the boundary. Set both together after Owner approval.
variable "document_hub_invoke_web_alias" {
  description = "RPL-647 Owner gate. true grants lambda:InvokeFunction on the document hub web alias to the release role only. Keep false until approved."
  type        = bool
  default     = false
}
