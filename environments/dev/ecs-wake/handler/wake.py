"""DEV wake Lambda: set desiredCount=1 for gateway, core and one product service.

Caller: the Cloudflare Worker, when the upstream is unavailable. Auth is HMAC-SHA256 over
"<X-Wake-Timestamp>.<raw body>" with a shared secret. Requests more than 60 seconds away from
now are rejected. The only action is UpdateService on an allow-listed service with desiredCount 0.
"""

import base64
import hashlib
import hmac
import json
import logging
import os

MAX_SKEW_SECONDS = 60
TIMESTAMP_HEADER = "x-wake-timestamp"
SIGNATURE_HEADER = "x-wake-signature"

log = logging.getLogger()
log.setLevel(logging.INFO)

# Injected by tests; created lazily from boto3 in Lambda.
_ecs = None
_secrets = None
# Read once per container (cold start). Rotating the secret needs a new container.
_secret = None


def _now():
    import time

    return int(time.time())


def _ecs_client():
    global _ecs
    if _ecs is None:
        import boto3

        _ecs = boto3.client("ecs")
    return _ecs


def _secrets_client():
    global _secrets
    if _secrets is None:
        import boto3

        _secrets = boto3.client("secretsmanager")
    return _secrets


def _shared_secret():
    global _secret
    if _secret is None:
        resp = _secrets_client().get_secret_value(SecretId=os.environ["WAKE_SECRET_ID"])
        value = resp.get("SecretString") or ""
        if not value:
            raise RuntimeError("wake secret is empty")
        _secret = value.encode("utf-8")
    return _secret


def _response(status, payload):
    return {
        "statusCode": status,
        "headers": {"content-type": "application/json"},
        "body": json.dumps(payload),
    }


def _raw_body(event):
    body = event.get("body") or ""
    if event.get("isBase64Encoded"):
        return base64.b64decode(body)
    return body.encode("utf-8")


def _verify(headers, body, secret, now):
    """Return None when the request is authentic and fresh, otherwise a short reason."""
    ts = headers.get(TIMESTAMP_HEADER, "")
    sig = headers.get(SIGNATURE_HEADER, "")
    if not ts or not sig:
        return "missing_auth"
    if not ts.isdigit():
        return "bad_timestamp"
    if abs(now - int(ts)) > MAX_SKEW_SECONDS:
        return "stale"
    expected = hmac.new(secret, ts.encode("ascii") + b"." + body, hashlib.sha256).hexdigest()
    if not hmac.compare_digest(expected, sig.strip().lower()):
        return "bad_signature"
    return None


def _targets():
    return json.loads(os.environ["WAKE_TARGETS"])


def _always():
    return json.loads(os.environ["WAKE_ALWAYS"])


def _wake(services):
    cluster = os.environ["WAKE_CLUSTER"]
    ecs = _ecs_client()
    resp = ecs.describe_services(cluster=cluster, services=services)
    if resp.get("failures"):
        raise RuntimeError("describe_services failures: %s" % resp["failures"])
    counts = {s["serviceName"]: s["desiredCount"] for s in resp["services"]}

    starting, already = [], []
    for name in services:
        if counts.get(name) == 0:
            ecs.update_service(cluster=cluster, service=name, desiredCount=1)
            starting.append(name)
        else:
            already.append(name)
    return starting, already


def handler(event, context):
    headers = {k.lower(): v for k, v in (event.get("headers") or {}).items()}
    body = _raw_body(event)

    try:
        reason = _verify(headers, body, _shared_secret(), _now())
    except Exception:
        log.exception("wake auth unavailable")
        return _response(500, {"error": "internal"})
    if reason:
        log.info("wake rejected: %s", reason)
        return _response(401, {"error": "unauthorized"})

    try:
        payload = json.loads(body or b"{}")
    except ValueError:
        return _response(400, {"error": "bad_json"})
    service = payload.get("service") if isinstance(payload, dict) else None
    targets = _targets()
    if service not in targets:
        return _response(400, {"error": "unknown_service"})

    services = list(dict.fromkeys(_always() + [targets[service]]))
    try:
        starting, already = _wake(services)
    except Exception:
        log.exception("wake failed for %s", service)
        return _response(500, {"error": "internal"})
    log.info("wake %s starting=%s already=%s", service, starting, already)
    return _response(202, {"starting": starting, "already": already})
