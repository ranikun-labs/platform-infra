# Pinned DEV input, committed on purpose. Passed LAST by the reusable plan workflow (and scripts/dev-terraform),
# so it overrides any secret tfvars. Config values only. Never put secrets here.
# Without this, a plan with the default input destroys the live wake resources.
ecs_wake_enabled = true
