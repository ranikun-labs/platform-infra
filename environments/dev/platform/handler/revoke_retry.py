"""STUB - NOT THE RETRY IMPLEMENTATION (RPL-448 M-20, OWNER_GATE).

Placeholder for the Lambda that the 15-minute EventBridge Scheduler invokes. It exists only when
revoke_retry_enabled = true (default false). Real retry logic does not exist yet.

The stub always fails on purpose. A silent success would hide missed snapshot revocations, so the Errors
alarm must fire until the real handler is approved and written. Do not enable revoke_retry_enabled while
this stub is deployed.

Interval and retry count (design O-7) are unresolved. The schedule's 15 minutes is a placeholder.
"""


def handler(event, context):
    raise RuntimeError(
        "revoke_retry STUB (RPL-448 M-20, OWNER_GATE): retry logic is not implemented. Do not enable."
    )
