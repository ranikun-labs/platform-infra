"""Render the DEV bootstrap IAM policies and trust documents, or check the committed copies for drift.

The committed fixtures (environments/dev/github-terraform-apply/tests/rendered/*.json) are what
test_bootstrap_policies.py checks. This script regenerates them from main.tf so they cannot drift:

  python3 .github/scripts/render_bootstrap_policies.py          # rewrite the fixtures
  python3 .github/scripts/render_bootstrap_policies.py --check  # fail if the fixtures differ from main.tf

How it renders: main.tf, variables.tf and outputs.tf are copied to a scratch directory. The backend block and the
provider block are replaced there with a provider that skips every credential and account lookup. Then
`terraform plan -out` runs (no apply, no backend, no AWS call), and `terraform show -json` gives the output values.
The committed main.tf is never modified.

Requires the terraform binary (CI pins 1.10.5). Set TERRAFORM to override the binary path.
"""

import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2] / "environments" / "dev" / "github-terraform-apply"
RENDERED = ROOT / "tests" / "rendered"

# Fixture name -> data source name in main.tf.
DOCUMENTS = {
    "ci_trust": "ci_trust",
    "github_settings_trust": "github_settings_trust",
    "github_settings_state": "github_settings_state",
    "ci_boundary": "ci_boundary",
    # RPL-499: DEV plan-only role (trust and inline policy). DEV only.
    "plan_trust": "plan_trust",
    "plan_policy": "plan",
    # RPL-400: oh-my-ai remote-harness deploy role (moved from CloudFormation).
    "omai_deploy_trust": "omai_deploy_trust",
    "omai_deploy_policy": "omai_deploy",
}

# Values are config only (no secrets). The account is a placeholder so committed fixtures never carry a real account id.
VARS = {
    "aws_account_id": "123456789012",
    "github_oidc_provider_arn": "arn:aws:iam::123456789012:oidc-provider/token.actions.githubusercontent.com",
}

SCRATCH_PROVIDER = """\
terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.80, < 7.0"
    }
  }
}

# Scratch-only: no credential, account, or metadata lookup, so rendering makes no AWS call.
provider "aws" {
  region                      = var.aws_region
  access_key                  = "render-only"
  secret_key                  = "render-only"
  skip_credentials_validation = true
  skip_requesting_account_id  = true
  skip_metadata_api_check     = true
  skip_region_validation      = true
}
"""


def normalize(text):
    return json.dumps(json.loads(text), indent=2, sort_keys=False) + "\n"


def terraform_bin():
    return os.environ.get("TERRAFORM", "terraform")


def run(args, cwd):
    result = subprocess.run(args, cwd=cwd, capture_output=True, text=True)
    if result.returncode != 0:
        # Print the tail only; a failing plan can echo variable values.
        sys.stderr.write("\n".join(result.stderr.splitlines()[-20:]) + "\n")
        raise SystemExit(f"{args[1]} failed (exit {result.returncode})")


def render():
    """Return {fixture name: normalized JSON text} rendered by Terraform from main.tf."""
    with tempfile.TemporaryDirectory() as scratch_str:
        scratch = Path(scratch_str)
        for name in ("main.tf", "omai-deploy-role.tf", "variables.tf", "outputs.tf"):
            shutil.copy(ROOT / name, scratch / name)
        (scratch / "scratch_provider.tf").write_text(SCRATCH_PROVIDER)
        outputs = "\n".join(
            f'output "{fixture}" {{\n  value = data.aws_iam_policy_document.{source}.json\n}}\n'
            for fixture, source in DOCUMENTS.items()
        )
        (scratch / "render_outputs.tf").write_text(outputs)

        tf = terraform_bin()
        var_args = [f"-var={k}={v}" for k, v in VARS.items()]
        run([tf, "init", "-backend=false", "-input=false", "-no-color"], scratch)
        run([tf, "plan", "-input=false", "-lock=false", "-no-color", "-out=render.tfplan", *var_args], scratch)
        shown = subprocess.run([tf, "show", "-json", "render.tfplan"], cwd=scratch, capture_output=True, text=True)
        if shown.returncode != 0:
            raise SystemExit("terraform show -json failed")
        plan = json.loads(shown.stdout)

    values = plan["planned_values"]["outputs"]
    rendered = {}
    for fixture in DOCUMENTS:
        raw = values[fixture]["value"]
        rendered[fixture] = normalize(raw)
    return rendered


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--check", action="store_true", help="fail instead of writing when fixtures differ")
    args = parser.parse_args()

    rendered = render()
    drift = []
    for fixture, text in rendered.items():
        path = RENDERED / f"{fixture}.json"
        current = path.read_text() if path.exists() else None
        if current != text:
            drift.append(fixture)
            if not args.check:
                path.write_text(text)

    if args.check:
        if drift:
            print("Rendered fixtures differ from main.tf: " + ", ".join(drift))
            print("Run: python3 .github/scripts/render_bootstrap_policies.py  (then review and commit)")
            return 1
        print(f"OK: {len(rendered)} rendered fixtures match main.tf")
        return 0

    print("Rewrote: " + (", ".join(drift) if drift else "nothing (already current)"))
    return 0


if __name__ == "__main__":
    sys.exit(main())
