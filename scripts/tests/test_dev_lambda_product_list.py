"""RPL-647 A: the DEV Lambda product list is one file (config/dev-lambda-products.json), read by lib.sh with jq.

Run: python3 -m unittest discover -s scripts/tests -p 'test_dev_lambda_product_list.py' -v
No AWS call: lib.sh is only sourced and resolve_product is called.
"""

import json
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
REAL_CONFIG = REPO / "config" / "dev-lambda-products.json"

# The values the product list must give (copied from the lib.sh case blocks before the move). Hard-coded on purpose:
# an independent check that the file did not change what the release does.
EXPECTED = {
    "finance": ("ranikun-finance-dev-lambda", "ranikun-labs/finance-harness-be", "live", "yes", "no", "", "no", ""),
    "carelog": ("ranikun-carelog-dev-lambda", "ranikun-labs/carelog-be", "live", "yes", "no", "", "no", ""),
    "document-hub": ("dev-platform-document-hub", "ranikun-labs/platform-services", "web mcp", "no", "no", "", "no",
                     "ranikun-labs/platform-services/.github/workflows/dev-document-hub-release.yml "
                     "ranikun-labs/platform-services/.github/workflows/dev-document-hub-rollback.yml"),
    "identity": ("ranikun-platform-dev-identity", "ranikun-labs/platform-services", "live", "yes", "yes",
                 "api.devai.ranikunlabs.com", "no", ""),
    "devai-oauth": ("dev-platform-oauth", "ranikun-labs/oh-my-ai", "live", "yes", "yes",
                    "oauth.devai.ranikunlabs.com", "yes",
                    "ranikun-labs/oh-my-ai/.github/workflows/dev-lambda-auto-deploy.yml "
                    "ranikun-labs/oh-my-ai/.github/workflows/dev-lambda-rollback.yml"),
    "devai-mcp": ("dev-platform-mcp-resource", "ranikun-labs/oh-my-ai", "live", "yes", "yes",
                  "mcp.devai.ranikunlabs.com", "yes",
                  "ranikun-labs/oh-my-ai/.github/workflows/dev-lambda-auto-deploy.yml "
                  "ranikun-labs/oh-my-ai/.github/workflows/dev-lambda-rollback.yml"),
}
FIELDS = ("FUNCTION_NAME", "ALLOWED_REPO", "RELEASE_ALIASES", "PRODUCT_HAS_DB", "ROUTE_REQUIRED", "ROUTE_DOMAIN",
          "BUILDER_MANIFEST", "CALLER_WORKFLOWS")


def _reject_duplicates(pairs):
    """object_pairs_hook: a product name that appears twice in the JSON is an error, not the last one silently."""
    seen = {}
    for key, value in pairs:
        if key in seen:
            raise ValueError(f"duplicate product name: {key}")
        seen[key] = value
    return seen


def load_products(path):
    return json.loads(Path(path).read_text(), object_pairs_hook=_reject_duplicates)["products"]


class ProductListTest(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="rpl647-list-"))
        # A copy of the scripts and the config, so a test can break the list without touching the repository.
        self.root = self.tmp / "repo"
        shutil.copytree(REPO / "scripts" / "dev-lambda-release", self.root / "scripts" / "dev-lambda-release")
        (self.root / "config").mkdir()
        shutil.copy(REAL_CONFIG, self.root / "config" / "dev-lambda-products.json")
        self.lib = self.root / "scripts" / "dev-lambda-release" / "lib.sh"

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    def write_config(self, data):
        if isinstance(data, str):
            (self.root / "config" / "dev-lambda-products.json").write_text(data)
        else:
            (self.root / "config" / "dev-lambda-products.json").write_text(json.dumps(data))

    def config(self):
        return json.loads((self.root / "config" / "dev-lambda-products.json").read_text())

    def resolve(self, product, env=None, path=None):
        script = (
            f'source "{self.lib}"; resolve_product "{product}"; '
            'printf "%s\\n" "$FUNCTION_NAME" "$ALLOWED_REPO" "$RELEASE_ALIASES" "$PRODUCT_HAS_DB" "$ROUTE_REQUIRED" '
            '"$ROUTE_DOMAIN" "$BUILDER_MANIFEST" "$CALLER_WORKFLOWS"'
        )
        run_env = {"PATH": path if path is not None else os.environ.get("PATH", "/usr/bin:/bin")}
        run_env.update(env or {})
        return subprocess.run(["bash", "-c", script], env=run_env, capture_output=True, text=True, timeout=60)

    def assert_refused(self, proc, message):
        self.assertEqual(proc.returncode, 1, proc.stdout + proc.stderr)
        self.assertIn(message, proc.stderr)

    # ---- the real file gives the same values as before the move
    def test_real_file_gives_the_values_the_release_used_before(self):
        for product, expected in EXPECTED.items():
            with self.subTest(product=product):
                proc = subprocess.run(["bash", "-c", f'source "{REPO}/scripts/dev-lambda-release/lib.sh"; '
                                       f'resolve_product "{product}"; printf "%s\\n" "$FUNCTION_NAME" "$ALLOWED_REPO" '
                                       '"$RELEASE_ALIASES" "$PRODUCT_HAS_DB" "$ROUTE_REQUIRED" "$ROUTE_DOMAIN" '
                                       '"$BUILDER_MANIFEST" "$CALLER_WORKFLOWS"'],
                                      capture_output=True, text=True, timeout=60)
                self.assertEqual(proc.returncode, 0, proc.stderr)
                self.assertEqual(tuple(proc.stdout.split("\n")[:8]), expected)

    # ---- unknown or empty products
    def test_unknown_product_is_refused(self):
        self.assert_refused(self.resolve("finance-x"), "allowlist")

    def test_empty_product_is_refused(self):
        self.assert_refused(self.resolve(""), "allowlist")

    # ---- the file is missing, broken, or wrong
    def test_missing_file_is_refused(self):
        (self.root / "config" / "dev-lambda-products.json").unlink()
        self.assert_refused(self.resolve("finance"), "product list file is missing")

    def test_broken_json_is_refused(self):
        self.write_config("{not json")
        self.assert_refused(self.resolve("finance"), "product list file is broken")

    def test_empty_products_object_is_refused(self):
        self.write_config({"products": {}})
        self.assert_refused(self.resolve("finance"), "product list file is broken")

    def test_empty_function_name_is_refused(self):
        data = self.config()
        data["products"]["finance"]["function_name"] = ""
        self.write_config(data)
        self.assert_refused(self.resolve("finance"), "function name is empty or invalid")

    def test_empty_alias_list_is_refused(self):
        data = self.config()
        data["products"]["finance"]["aliases"] = []
        self.write_config(data)
        self.assert_refused(self.resolve("finance"), "no alias to move")

    def test_bad_repository_is_refused(self):
        data = self.config()
        data["products"]["finance"]["repository"] = "no-slash"
        self.write_config(data)
        self.assert_refused(self.resolve("finance"), "repository is empty or invalid")

    # ---- two products on one function
    def test_two_products_on_one_function_are_refused(self):
        data = self.config()
        data["products"]["carelog"]["function_name"] = data["products"]["finance"]["function_name"]
        self.write_config(data)
        self.assert_refused(self.resolve("finance"), "one function for two products")
        self.assert_refused(self.resolve("carelog"), "one function for two products")

    # ---- jq is required and checked
    def test_missing_jq_is_refused(self):
        # A PATH with bash but no jq: the command check must stop before the file is read.
        bindir = self.tmp / "bin"
        bindir.mkdir()
        os.symlink(shutil.which("bash"), bindir / "bash")
        proc = self.resolve("finance", path=str(bindir))
        self.assert_refused(proc, "jq is missing")

    # ---- the file cannot be replaced from outside
    def test_environment_cannot_point_to_another_list(self):
        bogus = self.tmp / "other.json"
        bogus.write_text(json.dumps({"products": {"finance": {"function_name": "attacker-fn", "repository": "a/b",
                                                              "aliases": ["live"]}}}))
        proc = self.resolve("finance", env={"PRODUCT_CONFIG_FILE": str(bogus)})
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(proc.stdout.split("\n")[0], "ranikun-finance-dev-lambda")

    def test_lib_reads_only_the_fixed_relative_path(self):
        text = (REPO / "scripts" / "dev-lambda-release" / "lib.sh").read_text()
        self.assertEqual(text.count('PRODUCT_CONFIG_FILE="$LAMBDA_ROOT/config/dev-lambda-products.json"'), 1)
        self.assertNotIn("PRODUCT_CONFIG_FILE=${", text)


    # ---- review 234: each type and shape item must be present and of the right JSON type
    def test_each_boolean_item_must_be_a_real_boolean(self):
        for product in EXPECTED:
            for key in ("requires_db_check", "route_required", "writes_manifest"):
                for label, value in (("missing", "__missing__"), ("null", None), ("string", "true")):
                    with self.subTest(product=product, key=key, kind=label):
                        data = json.loads(REAL_CONFIG.read_text())  # fresh copy each subtest
                        if value == "__missing__":
                            del data["products"][product][key]
                        else:
                            data["products"][product][key] = value
                        self.write_config(data)
                        self.assert_refused(self.resolve(product), f"{product}.{key} must be true or false")

    def test_route_required_true_needs_a_public_host(self):
        for product, empty in (("identity", ""), ("devai-oauth", None), ("devai-mcp", "")):
            with self.subTest(product=product):
                data = self.config()
                data["products"][product]["public_host"] = empty
                self.write_config(data)
                self.assert_refused(self.resolve(product), f"{product}.public_host is required")

    def test_alias_names_have_a_safe_format(self):
        data = self.config()
        data["products"]["finance"]["aliases"] = ["live/../x"]
        self.write_config(data)
        self.assert_refused(self.resolve("finance"), "alias name with an invalid format")

    def test_aliases_must_be_strings(self):
        data = self.config()
        data["products"]["finance"]["aliases"] = [5]
        self.write_config(data)
        self.assert_refused(self.resolve("finance"), "aliases must be a list of names")

    def test_caller_file_must_sit_under_the_product_repository(self):
        data = self.config()
        data["products"]["devai-mcp"]["caller_workflows"]["release"] = [
            "ranikun-labs/platform-services/.github/workflows/dev-lambda-auto-deploy.yml"]
        self.write_config(data)
        self.assert_refused(self.resolve("devai-mcp"), "caller file outside its repository")

    # ---- the product names are exactly the six expected ones (duplicates are refused by the loader below)
    def test_product_names_are_exactly_the_expected_six(self):
        self.assertEqual(set(load_products(REAL_CONFIG)), set(EXPECTED))
        self.assertEqual(len(EXPECTED), 6)

    def test_duplicate_product_name_in_the_json_is_refused(self):
        text = REAL_CONFIG.read_text()
        dup = text.replace('"finance": {', '"finance": {"function_name": "x", "repository": "a/b", "aliases": ["live"],'
                           ' "caller_workflows": {"release": [], "rollback": []}, "requires_db_check": true,'
                           ' "route_required": false, "public_host": null, "writes_manifest": false},\n    "finance": {', 1)
        self.assertNotEqual(dup, text)
        path = self.tmp / "dup.json"
        path.write_text(dup)
        with self.assertRaises(ValueError):
            load_products(path)
        self.assertEqual(len(set(EXPECTED)), 6)


if __name__ == "__main__":
    unittest.main()
