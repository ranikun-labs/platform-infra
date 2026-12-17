# Pinned DEV input, committed on purpose. Passed LAST by the DEV plan action (and scripts/dev-terraform),
# so it overrides any secret tfvars. Config values only. Never put secrets here.
idle_scale_to_zero_enabled = true
notify_ses_enabled         = true
# RPL-537: DevAI V0.1 launch domain (Owner decision relayed 2026-12-17). Exact origin, not a secret.
devai_fe_origin = "https://devai.ranikunlabs.com"
