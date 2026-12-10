"""STUB - NOT THE REVOKE IMPLEMENTATION (RPL-448 M-20).

Placeholder package for the snapshot_revoke Lambda that the 15-minute EventBridge Scheduler targets.
It is created only when revoke_retry_enabled = true (default false).

The stub always fails on purpose. A silent success would hide missed revocations, so the Errors alarm
must fire until the real retry handler is approved and written. Do not enable revoke_retry_enabled
with this stub in place.

The real handler also needs a design decision first: snapshot_revoke's IAM role has UpdateItem only
(design §9.6.1, U-10 test), so it cannot Query revoke-retry-index.
"""


def handler(event, context):
    raise RuntimeError(
        "snapshot_revoke retry handler is a stub (RPL-448 M-20). Implementation is not approved yet."
    )
