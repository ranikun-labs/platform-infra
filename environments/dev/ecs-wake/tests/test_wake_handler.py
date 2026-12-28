"""Unit tests for the DEV wake handler. Stubbed ECS and Secrets Manager clients; no AWS calls, no boto3 needed.

Run: python3 -B -m unittest discover -s environments/dev/ecs-wake/tests -p 'test_*.py' -v
"""

import base64
import hashlib
import hmac
import json
import logging
import os
import sys
import unittest

HANDLER_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "handler")
sys.path.insert(0, os.path.abspath(HANDLER_DIR))

import wake  # noqa: E402

SECRET = b"test-secret-not-real"
OLD_KEY = b"test-old-key-not-real"
NEW_KEY = b"test-new-key-not-real"
NOW = 1_800_000_000
GATEWAY = "ranikun-platform-dev-gateway"
CORE = "ranikun-platform-dev-core"
CARELOG = "ranikun-carelog-dev-api"
FINANCE = "ranikun-finance-dev-api"
ENV = {
    "WAKE_CLUSTER": "dev-shared",
    "WAKE_SECRET_ID": "ranikun/dev/ecs-wake/hmac",
    "WAKE_TARGETS": json.dumps({"carelog": CARELOG, "finance": FINANCE}),
    "WAKE_ALWAYS": json.dumps([GATEWAY, CORE]),
}


class FakeEcs:
    def __init__(self, counts):
        self.counts = counts
        self.updates = []

    def describe_services(self, cluster, services):
        assert cluster == "dev-shared"
        found = [{"serviceName": s, "desiredCount": self.counts[s]} for s in services if s in self.counts]
        failures = [{"arn": s, "reason": "MISSING"} for s in services if s not in self.counts]
        return {"services": found, "failures": failures}

    def update_service(self, cluster, service, desiredCount):
        assert cluster == "dev-shared" and desiredCount == 1
        self.updates.append(service)
        self.counts[service] = desiredCount
        return {}


class FakeSecrets:
    def __init__(self, value=SECRET.decode()):
        self.value = value
        self.calls = 0

    def get_secret_value(self, SecretId):
        assert SecretId == ENV["WAKE_SECRET_ID"]
        self.calls += 1
        return {"SecretString": self.value}


def sign(body: bytes, ts: int, secret: bytes = SECRET) -> str:
    return hmac.new(secret, str(ts).encode() + b"." + body, hashlib.sha256).hexdigest()


def event(service_body, ts=NOW, sig=None, headers_extra=None, body_bytes=None):
    body = body_bytes if body_bytes is not None else json.dumps(service_body).encode()
    if sig is None:
        sig = sign(body, ts)
    headers = {"X-Wake-Timestamp": str(ts), "X-Wake-Signature": sig}
    headers.update(headers_extra or {})
    return {"headers": headers, "body": body.decode("utf-8")}


class WakeHandlerTest(unittest.TestCase):
    def setUp(self):
        self._old_env = dict(os.environ)
        os.environ.update(ENV)
        self.clock = NOW
        wake._now = lambda: self.clock
        wake._keys = None
        wake._keys_fetched_at = 0
        self.secrets = FakeSecrets()
        wake._secrets = self.secrets
        self.ecs = FakeEcs({GATEWAY: 0, CORE: 0, CARELOG: 0, FINANCE: 0})
        wake._ecs = self.ecs

    def tearDown(self):
        os.environ.clear()
        os.environ.update(self._old_env)
        wake._ecs = None
        wake._secrets = None
        wake._keys = None
        wake._keys_fetched_at = 0

    # HMAC auth

    def test_valid_signature_wakes_gateway_core_and_target(self):
        resp = wake.handler(event({"service": "carelog"}), None)
        self.assertEqual(resp["statusCode"], 202)
        body = json.loads(resp["body"])
        self.assertEqual(body, {"starting": [GATEWAY, CORE, CARELOG], "already": []})
        self.assertEqual(self.ecs.updates, [GATEWAY, CORE, CARELOG])

    def test_bad_signature_is_401_and_touches_nothing(self):
        resp = wake.handler(event({"service": "carelog"}, sig="0" * 64), None)
        self.assertEqual(resp["statusCode"], 401)
        self.assertEqual(self.ecs.updates, [])

    def test_signature_over_different_body_is_rejected(self):
        signed_for_finance = sign(b'{"service": "finance"}', NOW)
        ev = event({"service": "carelog"}, sig=signed_for_finance)
        self.assertEqual(wake.handler(ev, None)["statusCode"], 401)
        self.assertEqual(self.ecs.updates, [])

    def test_wrong_secret_is_rejected(self):
        body = json.dumps({"service": "carelog"}).encode()
        ev = event(None, sig=sign(body, NOW, secret=b"other"), body_bytes=body)
        self.assertEqual(wake.handler(ev, None)["statusCode"], 401)

    def test_stale_timestamp_is_rejected(self):
        ev = event({"service": "carelog"}, ts=NOW - 61)
        self.assertEqual(wake.handler(ev, None)["statusCode"], 401)
        self.assertEqual(self.ecs.updates, [])

    def test_future_timestamp_beyond_skew_is_rejected(self):
        ev = event({"service": "carelog"}, ts=NOW + 61)
        self.assertEqual(wake.handler(ev, None)["statusCode"], 401)

    def test_skew_of_exactly_60_seconds_is_accepted(self):
        ev = event({"service": "finance"}, ts=NOW - 60)
        self.assertEqual(wake.handler(ev, None)["statusCode"], 202)

    def test_timestamp_altered_after_signing_is_rejected(self):
        body = json.dumps({"service": "carelog"}).encode()
        sig = sign(body, NOW)
        ev = event(None, ts=NOW + 1, sig=sig, body_bytes=body)
        self.assertEqual(wake.handler(ev, None)["statusCode"], 401)

    def test_missing_headers_are_rejected(self):
        ev = {"headers": {}, "body": json.dumps({"service": "carelog"})}
        self.assertEqual(wake.handler(ev, None)["statusCode"], 401)

    def test_non_numeric_timestamp_is_rejected(self):
        ev = event({"service": "carelog"}, sig="x")
        ev["headers"]["X-Wake-Timestamp"] = "not-a-number"
        self.assertEqual(wake.handler(ev, None)["statusCode"], 401)

    def test_header_names_are_case_insensitive(self):
        body = json.dumps({"service": "finance"}).encode()
        ev = {"headers": {"x-wake-timestamp": str(NOW), "x-wake-signature": sign(body, NOW)}, "body": body.decode()}
        self.assertEqual(wake.handler(ev, None)["statusCode"], 202)

    def test_base64_body_is_verified_over_decoded_bytes(self):
        body = json.dumps({"service": "finance"}).encode()
        ev = {
            "headers": {"x-wake-timestamp": str(NOW), "x-wake-signature": sign(body, NOW)},
            "body": base64.b64encode(body).decode(),
            "isBase64Encoded": True,
        }
        self.assertEqual(wake.handler(ev, None)["statusCode"], 202)

    def test_secret_read_failure_fails_closed(self):
        self.secrets.value = ""
        resp = wake.handler(event({"service": "carelog"}), None)
        self.assertEqual(resp["statusCode"], 500)
        self.assertEqual(self.ecs.updates, [])

    # Secret cache and two-key rotation

    def test_secret_is_cached_within_ttl(self):
        wake.handler(event({"service": "carelog"}), None)
        self.clock += wake.SECRET_TTL_SECONDS - 1
        wake.handler(event({"service": "finance"}, ts=self.clock), None)
        self.assertEqual(self.secrets.calls, 1)

    def test_secret_is_refetched_after_ttl(self):
        wake.handler(event({"service": "carelog"}), None)
        self.clock += wake.SECRET_TTL_SECONDS
        wake.handler(event({"service": "finance"}, ts=self.clock), None)
        self.assertEqual(self.secrets.calls, 2)

    def test_rotation_new_key_is_picked_up_after_ttl(self):
        self.assertEqual(wake.handler(event({"service": "carelog"}), None)["statusCode"], 202)
        self.secrets.value = json.dumps({"current": NEW_KEY.decode(), "previous": SECRET.decode()})
        self.clock += wake.SECRET_TTL_SECONDS
        body = json.dumps({"service": "finance"}).encode()
        ev = event(None, ts=self.clock, sig=sign(body, self.clock, secret=NEW_KEY), body_bytes=body)
        self.assertEqual(wake.handler(ev, None)["statusCode"], 202)

    def test_two_active_keys_both_verify_during_rotation(self):
        self.secrets.value = json.dumps({"current": NEW_KEY.decode(), "previous": OLD_KEY.decode()})
        body = json.dumps({"service": "finance"}).encode()
        for key in (NEW_KEY, OLD_KEY):
            with self.subTest(key=key):
                ev = event(None, sig=sign(body, NOW, secret=key), body_bytes=body)
                self.assertEqual(wake.handler(ev, None)["statusCode"], 202)

    def test_third_key_is_rejected_with_two_active_keys(self):
        self.secrets.value = json.dumps({"current": NEW_KEY.decode(), "previous": OLD_KEY.decode()})
        body = json.dumps({"service": "finance"}).encode()
        ev = event(None, sig=sign(body, NOW, secret=b"third"), body_bytes=body)
        self.assertEqual(wake.handler(ev, None)["statusCode"], 401)

    def test_removed_previous_key_stops_working_after_ttl(self):
        self.secrets.value = json.dumps({"current": NEW_KEY.decode(), "previous": OLD_KEY.decode()})
        body = json.dumps({"service": "carelog"}).encode()
        self.assertEqual(wake.handler(event(None, sig=sign(body, NOW, secret=OLD_KEY), body_bytes=body), None)["statusCode"], 202)
        self.secrets.value = json.dumps({"current": NEW_KEY.decode()})
        self.clock += wake.SECRET_TTL_SECONDS
        body = json.dumps({"service": "carelog"}).encode()
        ev = event(None, ts=self.clock, sig=sign(body, self.clock, secret=OLD_KEY), body_bytes=body)
        self.assertEqual(wake.handler(ev, None)["statusCode"], 401)

    def test_json_secret_without_usable_key_fails_closed(self):
        for raw in ['{}', '{"current": ""}', '{"previous": ""}']:
            with self.subTest(raw=raw):
                wake._keys = None
                self.secrets.value = raw
                resp = wake.handler(event({"service": "carelog"}), None)
                self.assertEqual(resp["statusCode"], 500)
        self.assertEqual(self.ecs.updates, [])

    def test_refresh_failure_fails_closed_not_stale(self):
        wake.handler(event({"service": "carelog"}), None)
        self.ecs.counts = {GATEWAY: 0, CORE: 0, CARELOG: 0, FINANCE: 0}
        self.secrets.value = ""
        self.clock += wake.SECRET_TTL_SECONDS
        resp = wake.handler(event({"service": "finance"}, ts=self.clock), None)
        self.assertEqual(resp["statusCode"], 500)

    # Allow-list

    def test_finance_target_wakes_finance_not_carelog(self):
        resp = wake.handler(event({"service": "finance"}), None)
        self.assertEqual(json.loads(resp["body"])["starting"], [GATEWAY, CORE, FINANCE])
        self.assertNotIn(CARELOG, self.ecs.updates)

    def test_unknown_service_is_400_and_calls_no_ecs(self):
        for bad in ["gateway", "core", "", "carelog-dev", None]:
            with self.subTest(service=bad):
                resp = wake.handler(event({"service": bad}), None)
                self.assertEqual(resp["statusCode"], 400)
        self.assertEqual(self.ecs.updates, [])

    def test_non_object_body_is_400(self):
        resp = wake.handler(event(None, body_bytes=b'["carelog"]'), None)
        self.assertEqual(resp["statusCode"], 400)

    def test_bad_json_after_valid_signature_is_400(self):
        body = b"{not json"
        resp = wake.handler(event(None, body_bytes=body), None)
        self.assertEqual(resp["statusCode"], 400)

    # Idempotency

    def test_already_running_services_are_not_updated(self):
        self.ecs.counts[GATEWAY] = 1
        self.ecs.counts[CARELOG] = 2
        resp = wake.handler(event({"service": "carelog"}), None)
        self.assertEqual(json.loads(resp["body"]), {"starting": [CORE], "already": [GATEWAY, CARELOG]})
        self.assertEqual(self.ecs.updates, [CORE])

    def test_second_call_is_a_no_op(self):
        wake.handler(event({"service": "carelog"}), None)
        self.ecs.updates.clear()
        resp = wake.handler(event({"service": "carelog"}), None)
        self.assertEqual(json.loads(resp["body"]), {"starting": [], "already": [GATEWAY, CORE, CARELOG]})
        self.assertEqual(self.ecs.updates, [])

    def test_missing_service_fails_closed_with_500(self):
        del self.ecs.counts[CORE]
        resp = wake.handler(event({"service": "carelog"}), None)
        self.assertEqual(resp["statusCode"], 500)
        self.assertEqual(self.ecs.updates, [])


# Key source switch (RPL-636 step 6). Default is Secrets Manager; SSM Parameter Store SecureString is opt-in.
# Each request reads exactly one store. A failed read never falls back to the other store.

SSM_NAME = "/ranikun/dev/ecs-wake/hmac"
PROBE = "probe-value-must-not-leak-9f3a"


class FakeSsm:
    def __init__(self, value=SECRET.decode(), error=None):
        self.value = value
        self.error = error
        self.calls = []

    def get_parameter(self, Name, WithDecryption):
        assert WithDecryption is True
        self.calls.append(Name)
        if self.error is not None:
            raise self.error
        return {"Parameter": {"Value": self.value}}


class SsmSourceTest(unittest.TestCase):
    def setUp(self):
        self._old_env = dict(os.environ)
        os.environ.update(ENV)
        os.environ.pop("WAKE_HMAC_SOURCE", None)
        os.environ.pop("WAKE_SSM_PARAMETER_NAME", None)
        self.clock = NOW
        wake._now = lambda: self.clock
        wake._keys = None
        wake._keys_fetched_at = 0
        self.secrets = FakeSecrets()
        wake._secrets = self.secrets
        self.ssm = FakeSsm()
        wake._ssm = self.ssm
        self.ecs = FakeEcs({GATEWAY: 0, CORE: 0, CARELOG: 0, FINANCE: 0})
        wake._ecs = self.ecs

    def tearDown(self):
        os.environ.clear()
        os.environ.update(self._old_env)
        wake._ecs = None
        wake._secrets = None
        wake._ssm = None
        wake._keys = None
        wake._keys_fetched_at = 0

    def use_ssm(self, name=SSM_NAME):
        os.environ["WAKE_HMAC_SOURCE"] = "ssm"
        os.environ["WAKE_SSM_PARAMETER_NAME"] = name

    def captured_logs(self):
        records = []

        class Capture(logging.Handler):
            def emit(self, record):
                records.append(self.format(record))

        handler = Capture()
        handler.setFormatter(logging.Formatter())
        root = logging.getLogger()
        root.addHandler(handler)
        self.addCleanup(root.removeHandler, handler)
        return records

    def test_default_source_reads_secrets_manager_and_never_ssm(self):
        resp = wake.handler(event({"service": "carelog"}), None)
        self.assertEqual(resp["statusCode"], 202)
        self.assertEqual(self.secrets.calls, 1)
        self.assertEqual(self.ssm.calls, [])

    def test_ssm_source_reads_only_the_exact_parameter_and_wakes(self):
        self.use_ssm()
        resp = wake.handler(event({"service": "finance"}), None)
        self.assertEqual(resp["statusCode"], 202)
        self.assertEqual(self.ssm.calls, [SSM_NAME])
        self.assertEqual(self.secrets.calls, 0)
        self.assertEqual(self.ecs.updates, [GATEWAY, CORE, FINANCE])

    def test_ssm_source_rejects_bad_signature_with_no_fallback(self):
        self.use_ssm()
        resp = wake.handler(event({"service": "carelog"}, sig="0" * 64), None)
        self.assertEqual(resp["statusCode"], 401)
        self.assertEqual(self.secrets.calls, 0)
        self.assertEqual(self.ecs.updates, [])

    def test_ssm_rotation_json_accepts_both_keys(self):
        self.use_ssm()
        self.ssm.value = json.dumps({"current": NEW_KEY.decode(), "previous": OLD_KEY.decode()})
        body = json.dumps({"service": "finance"}).encode()
        for key in (NEW_KEY, OLD_KEY):
            with self.subTest(key=key):
                wake._keys = None
                ev = event(None, sig=sign(body, NOW, secret=key), body_bytes=body)
                self.assertEqual(wake.handler(ev, None)["statusCode"], 202)

    def test_ssm_read_failure_fails_closed_without_secrets_manager_fallback(self):
        self.use_ssm()
        self.ssm.error = RuntimeError("ssm unavailable")
        resp = wake.handler(event({"service": "carelog"}), None)
        self.assertEqual(resp["statusCode"], 500)
        self.assertEqual(self.secrets.calls, 0)
        self.assertEqual(self.ecs.updates, [])

    def test_ssm_empty_or_malformed_value_fails_closed(self):
        self.use_ssm()
        for raw in ["", "{}", '{"current": ""}', '{"previous": ""}', '{"current": 5}', '{not json']:
            with self.subTest(raw=raw):
                wake._keys = None
                self.ssm.value = raw
                resp = wake.handler(event({"service": "carelog"}), None)
                self.assertEqual(resp["statusCode"], 500)
        self.assertEqual(self.secrets.calls, 0)
        self.assertEqual(self.ecs.updates, [])

    def test_ssm_secret_is_cached_within_ttl(self):
        self.use_ssm()
        wake.handler(event({"service": "carelog"}), None)
        self.clock += wake.SECRET_TTL_SECONDS - 1
        wake.handler(event({"service": "finance"}, ts=self.clock), None)
        self.assertEqual(len(self.ssm.calls), 1)

    def test_unknown_source_value_fails_closed_before_any_read(self):
        for src in ["", "SSM", "ssm ", "file", "both"]:
            with self.subTest(source=src):
                os.environ["WAKE_HMAC_SOURCE"] = src
                wake._keys = None
                resp = wake.handler(event({"service": "carelog"}), None)
                self.assertEqual(resp["statusCode"], 500)
        self.assertEqual(self.ssm.calls, [])
        self.assertEqual(self.secrets.calls, 0)
        self.assertEqual(self.ecs.updates, [])

    def test_parameter_name_outside_exact_service_path_fails_closed(self):
        bad_names = [
            "/ranikun/dev/ecs-wake/*",
            "/ranikun/dev/ecs-wake/?",
            "/ranikun/dev/ecs-wake/",
            "/ranikun/dev/carelog/hmac",
            "/ranikun/prod/ecs-wake/hmac",
            "ranikun/dev/ecs-wake/hmac",
            "",
        ]
        for name in bad_names:
            with self.subTest(name=name):
                self.use_ssm(name)
                wake._keys = None
                resp = wake.handler(event({"service": "carelog"}), None)
                self.assertEqual(resp["statusCode"], 500)
        self.assertEqual(self.ssm.calls, [])
        self.assertEqual(self.ecs.updates, [])

    def test_secret_value_never_reaches_logs_or_response(self):
        logs = self.captured_logs()
        self.use_ssm()
        # Malformed value that contains the probe: fails closed.
        self.ssm.value = '{"current": "' + PROBE
        resp = wake.handler(event({"service": "carelog"}), None)
        self.assertEqual(resp["statusCode"], 500)
        self.assertNotIn(PROBE, resp["body"])
        # Valid key that does not match the signature: rejected, the key is never echoed.
        wake._keys = None
        self.ssm.value = PROBE
        resp = wake.handler(event({"service": "carelog"}, sig="0" * 64), None)
        self.assertEqual(resp["statusCode"], 401)
        self.assertNotIn(PROBE, resp["body"])
        # SSM call error that carries the probe text: the error text must not be logged.
        wake._keys = None
        self.ssm.error = RuntimeError("boom " + PROBE)
        self.assertEqual(wake.handler(event({"service": "carelog"}), None)["statusCode"], 500)
        self.assertTrue(logs, "failure paths must still log something")
        self.assertFalse(any(PROBE in line for line in logs), "secret value leaked into logs")

    def test_terraform_root_never_creates_or_reads_the_ssm_value(self):
        root = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
        for name in os.listdir(root):
            if not name.endswith(".tf"):
                continue
            with open(os.path.join(root, name), encoding="utf-8") as fh:
                text = fh.read()
            with self.subTest(file=name):
                self.assertNotIn('resource "aws_ssm_parameter"', text)
                self.assertNotIn('data "aws_ssm_parameter"', text)


if __name__ == "__main__":
    unittest.main()
