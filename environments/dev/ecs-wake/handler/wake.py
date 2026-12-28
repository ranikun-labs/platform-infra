"""DEV wake Lambda: set desiredCount=1 for gateway, core and one product service.

Caller: the Cloudflare Worker, when the upstream is unavailable. Auth is HMAC-SHA256 over
"<X-Wake-Timestamp>.<raw body>" with a shared secret. Requests more than 60 seconds away from
now are rejected. The only action is UpdateService on an allow-listed service with desiredCount 0.

Key source: WAKE_HMAC_SOURCE selects one store per deploy. Unset or "secretsmanager" reads WAKE_SECRET_ID
(Secrets Manager SecretString). "ssm" reads WAKE_SSM_PARAMETER_NAME (SSM SecureString, decrypted). A failed,
empty or malformed read rejects the request; the other store is never tried.

Secret format (Secrets Manager SecretString, or SSM Value):
- plain string: the single active key.
- JSON object {"current": "...", "previous": "..."}: two active keys during rotation. Either key
  verifies. Remove "previous" once every caller signs with "current".
The secret is cached for SECRET_TTL_SECONDS. After a rotation, callers switch to the new key
within that TTL. Refresh failures fail closed (HTTP 500), never with a stale key.

Response contract: 202 means ECS accepted UpdateService. It does NOT mean the service is healthy.
ECS starts tasks asynchronously, so the Frontend must poll the service health endpoint until it
returns OK. DB warm-up: if Aurora is paused, the first DB connection wakes it. Early connection
errors for roughly the first minute after a 202 are expected. Treat them as "still starting",
not as failure.
"""

import base64
import hashlib
import hmac
import json
import logging
import os
import re

MAX_SKEW_SECONDS = 60
SECRET_TTL_SECONDS = 300
TIMESTAMP_HEADER = "x-wake-timestamp"
SIGNATURE_HEADER = "x-wake-signature"

# Key source (RPL-636): exactly one store is read per request, chosen by WAKE_HMAC_SOURCE.
# Unset means secretsmanager (the current behavior). Any other value fails closed; there is no fallback.
HMAC_SOURCES = ("secretsmanager", "ssm")
DEFAULT_HMAC_SOURCE = "secretsmanager"
# SSM names must stay under the service-only path. No wildcard or other characters are accepted.
SSM_NAME_PATTERN = re.compile(r"/ranikun/dev/ecs-wake/[A-Za-z0-9_.-]+")

log = logging.getLogger()
log.setLevel(logging.INFO)

# Injected by tests; created lazily from boto3 in Lambda.
_ecs = None
_secrets = None
_ssm = None
# Cached HMAC keys, current first. Refreshed when older than SECRET_TTL_SECONDS.
_keys = None
_keys_fetched_at = 0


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


def _ssm_client():
    global _ssm
    if _ssm is None:
        import boto3

        _ssm = boto3.client("ssm")
    return _ssm


def _hmac_source():
    # Error messages name the variable, never its value.
    source = os.environ.get("WAKE_HMAC_SOURCE", DEFAULT_HMAC_SOURCE)
    if source not in HMAC_SOURCES:
        raise RuntimeError("WAKE_HMAC_SOURCE is not a known source")
    return source


def _read_raw_secret():
    """Read the HMAC key text from the one selected store. Never falls back to the other store."""
    if _hmac_source() == "ssm":
        name = os.environ.get("WAKE_SSM_PARAMETER_NAME", "")
        if not SSM_NAME_PATTERN.fullmatch(name):
            raise RuntimeError("WAKE_SSM_PARAMETER_NAME is outside the wake path")
        resp = _ssm_client().get_parameter(Name=name, WithDecryption=True)
        return resp["Parameter"]["Value"] or ""
    resp = _secrets_client().get_secret_value(SecretId=os.environ["WAKE_SECRET_ID"])
    return resp.get("SecretString") or ""


def _parse_secret(raw):
    """Return the active keys as bytes, current first. Raise when no key is usable."""
    if raw.startswith("{"):
        obj = json.loads(raw)
        candidates = [obj.get("current"), obj.get("previous")]
    else:
        candidates = [raw]
    keys = tuple(k.encode("utf-8") for k in candidates if k)
    if not keys:
        raise RuntimeError("wake secret has no usable key")
    return keys


def _shared_secrets():
    global _keys, _keys_fetched_at
    now = _now()
    if _keys is None or now - _keys_fetched_at >= SECRET_TTL_SECONDS:
        _keys = _parse_secret(_read_raw_secret())
        _keys_fetched_at = now
    return _keys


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


def _verify(headers, body, secrets, now):
    """Return None when the request is authentic and fresh, otherwise a short reason."""
    ts = headers.get(TIMESTAMP_HEADER, "")
    sig = headers.get(SIGNATURE_HEADER, "")
    if not ts or not sig:
        return "missing_auth"
    if not ts.isdigit():
        return "bad_timestamp"
    if abs(now - int(ts)) > MAX_SKEW_SECONDS:
        return "stale"
    presented = sig.strip().lower()
    for key in secrets:
        expected = hmac.new(key, ts.encode("ascii") + b"." + body, hashlib.sha256).hexdigest()
        if hmac.compare_digest(expected, presented):
            return None
    return "bad_signature"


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
        reason = _verify(headers, body, _shared_secrets(), _now())
    except Exception as exc:
        # Log the exception class only. A message or traceback from the key read could carry key material.
        log.error("wake auth unavailable: %s", type(exc).__name__)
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
    # 202 = UpdateService accepted. Health is not checked here; the caller polls it.
    return _response(202, {"starting": starting, "already": already})
