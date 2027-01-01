#!/usr/bin/env python3
"""Conservative dependency selection and the stable Flake Check gate."""

import argparse
import json
import os
import re
import subprocess
import sys
import tempfile
from datetime import datetime
from pathlib import Path

SYSTEM = "x86_64-linux"
LIFECYCLE = "microvm-lifecycle"
CROWDSEC = {"crowdsec-http", "crowdsec-observability"}
ARCHIVE = {"security-log-archive", "security-log-archive-runtime"}
HOST_AUDIT = {"host-access-audit", "host-access-audit-runtime"}
DOWNLOADERS = {"downloader-sandbox", "downloader-sandbox-runtime"}
INGRESS = {"host-ingress", "host-ingress-runtime"}
EXECUTION = {"execution-audit", "execution-audit-runtime"}
MATRIX = {
    "identity-oidc",
    "matrix-whatsapp-lifecycle",
    "matrix-baseline",
    "matrix-whatsapp-bridge",
    "microvm-publication",
    "blackbox-observability",
    "microvm-network-policy",
}
JELLYFIN = {"jellyfin-firewall", "jellyfin-microvm"}
# Checks wired to Snowfall's real configuration, plus its HM composition tests.
SNOWFALL = {
    "libvirt-firmware",
    "sandfly-target",
    "user-accounts",
    "victoriametrics",
    "package-scopes",
    "yubikey",
}
GENERATED_DEPLOY_CHECKS = {"deploy-schema", "deploy-activate"}
DEPLOYMENT = GENERATED_DEPLOY_CHECKS | {
    "controlled-deployment",
    "deployment-provenance",
}
BUILD_WORKERS = ("deployment", "runtime", "grouped")
WORKERS = ("evaluate", *BUILD_WORKERS, "lifecycle")
PLAN_FLAGS = ("full", *WORKERS, "crowdsec")
# This inventory supports selective mappings. Full builds discover Nix attributes.
CHECKS = {
    "actual-pilot",
    "beets-import",
    "codex-mutable-settings",
    "cross-seed",
    "grafana-alerts",
    "grafana-plugins",
    "kde-options",
    "microvm-library",
    "ollama-bindings",
    "ollama-startup",
    "package-scopes",
    "rustdesk-config",
    "rustdesk-greeter",
    "seerr",
    "service-families",
    "unpackerr",
    "user-registry",
    "microvm-borgbackup",
    "identity-oidc",
    "grafana-oidc",
    "persistence-recovery-runtime",
    "paperless-preparation",
    *DEPLOYMENT,
    "matrix-whatsapp-lifecycle",
    "architecture-inventory",
    "formatting",
    "cloudflare-metrics",
    "microvm-publication",
    "matrix-baseline",
    "matrix-whatsapp-bridge",
    "blackbox-observability",
    "crowdsec-http",
    "crowdsec-observability",
    LIFECYCLE,
    "microvm-network-policy",
    "jellyfin-firewall",
    "jellyfin-microvm",
    "libvirt-firmware",
    "kwallet-tpm",
    "yubikey",
    "sandfly-target",
    "sandfly-runtime",
    "scrutiny",
    "role-defaults",
    "user-accounts",
    "snowfall-guest",
    "online-accounts",
    "google-drive",
    "victoriametrics",
    *ARCHIVE,
    *HOST_AUDIT,
    *DOWNLOADERS,
    *INGRESS,
    *EXECUTION,
}
# Exact file mappings only: new files under auto-loaded trees default to full.
# Shared Traefik, Cloudflared, Prometheus, Grafana, loaders, lib helpers, and
# common VM infrastructure deliberately remain unmapped.
# The deployment record schema defines runtime image types and stays unmapped.
DEPENDENCIES = {
    "hosts/snowfall/packages.nix": SNOWFALL,
    "home/overrides/user/zeno-snowfall.nix": SNOWFALL,
    "hosts/snowfall/guest/default.nix": SNOWFALL | {"snowfall-guest"},
    "hosts/snowfall/guest/pam_guest_session.c": {"snowfall-guest"},
    "hosts/snowfall/guest/guest.nft": {"snowfall-guest"},
    "hosts/snowfall/guest/seed.py": {"snowfall-guest"},
    "tests/snowfall_guest_seed.py": {"snowfall-guest"},
    "scripts/google_drive_provider.py": {"google-drive"},
    "tests/google_drive_provider_test.py": {"google-drive"},
    "tests/google_drive_signon_test.py": {"google-drive"},
    "tests/microvm_borg_runtime.py": {"microvm-borgbackup"},
    "tests/runtime_secret_environment_test.py": {"paperless-preparation"},
    "tests/proton_bridge_init_test.py": {"paperless-preparation"},
    "lib/downloader-service-sandbox.nix": DOWNLOADERS,
    "modules/services/qbittorrent.nix": DOWNLOADERS | {"microvm-library", "cross-seed"},
    "modules/services/sabnzbd.nix": DOWNLOADERS | {"microvm-library"},
    "tests/deployment_prepare_test.py": {"controlled-deployment"},
    "tests/deployment_sentinel_test.py": {"controlled-deployment"},
    "lib/host-ingress-guard.nix": INGRESS,
    "modules/security/host-ingress.nix": INGRESS,
    "tests/host_ingress_test.py": INGRESS,
    "tests/deployment_record_test.py": {"deployment-provenance"},
    "tests/actual-pilot-check.nix": {"actual-pilot"},
    "tests/architecture-inventory-check.nix": {"architecture-inventory"},
    "tests/host_workflows.py": {"architecture-inventory"},
    "modules/security/kwallet-tpm.nix": {"kwallet-tpm"},
    "packages/kwallet-tpm/default.nix": {"kwallet-tpm"},
    "packages/kwallet-tpm/pam_kwallet_tpm.c": {"kwallet-tpm"},
    "packages/kwallet-tpm/enroll.py": {"kwallet-tpm"},
    "tests/rustdesk-greeter-env.patch": {"rustdesk-config"},
    "tests/kwallet_tpm_test.py": {"kwallet-tpm"},
    "tests/kwallet_tpm_pam_fixture.c": {"kwallet-tpm"},
    "modules/services/scripts/cloudflare_metrics.py": {"cloudflare-metrics"},
    "hosts/blizzard/monitoring/cloudflare-alerts.nix": {
        "cloudflare-metrics",
        "grafana-alerts",
    },
    "dashboards/host/blizzard/cloudflare-overview.json": {"cloudflare-metrics"},
    "modules/services/crowdsec.nix": CROWDSEC | MATRIX,
    "hosts/blizzard/security/crowdsec.nix": CROWDSEC | MATRIX | ARCHIVE,
    "hosts/blizzard/monitoring/crowdsec.nix": CROWDSEC | EXECUTION,
    "modules/security/execution-audit.nix": EXECUTION | ARCHIVE,
    "tests/execution_audit_test.py": EXECUTION | ARCHIVE,
    "hosts/blizzard/monitoring/crowdsec-alerts.nix": CROWDSEC | {"grafana-alerts"},
    "dashboards/host/blizzard/crowdsec.json": CROWDSEC,
    "modules/services/matrix-synapse.nix": MATRIX,
    "modules/services/matrix-authentication-service.nix": MATRIX,
    "vms/matrix-synapse.nix": MATRIX,
    "vms/matrix-whatsapp.nix": MATRIX,
    "vms/matrix-storage.nix": MATRIX,
    "modules/services/blackbox.nix": {"blackbox-observability", "grafana-alerts"},
    "hosts/blizzard/monitoring/blackbox.nix": {
        "blackbox-observability",
        "grafana-alerts",
    },
    "dashboards/shared/service-availability.json": {"blackbox-observability"},
    "modules/services/jellyfin.nix": JELLYFIN,
    "modules/programs/jellyfin-gpu.nix": JELLYFIN,
    "modules/programs/jellyfin-web-skip-intro.nix": JELLYFIN,
    "vms/jellyfin.nix": JELLYFIN,
    # The contracts inject fixtures. Keep vms/jellyfin-settings.nix unmapped.
    "tests/jellyfin-firewall-test.py": {"jellyfin-firewall"},
    "tests/sandfly-ssh-test.py": {"sandfly-target"},
    "tests/sandfly-ssh-validator-test.py": {"sandfly-target"},
    "tests/sandfly-firewall-test.py": {"sandfly-target"},
    "modules/services/security-log-archive.nix": ARCHIVE
    | HOST_AUDIT
    | {"grafana-alerts"},
    "modules/security/host-access-audit.nix": HOST_AUDIT | ARCHIVE,
    "tests/host_access_audit_test.py": HOST_AUDIT,
    "tests/host_access_audit_runtime.py": HOST_AUDIT,
    "dashboards/shared/host-access-audit.json": HOST_AUDIT,
    "dashboards/host/blizzard/service-access-audit.json": ARCHIVE,
    "tests/service-access-audit.nix": ARCHIVE,
    "tests/service-access-audit-frames.nix": ARCHIVE,
    "tests/service_access_audit_frames.cjs": ARCHIVE,
    "tests/service_access_audit_test.py": ARCHIVE,
    "tests/service_access_audit_runtime.py": ARCHIVE,
    "lib/security-log-archive-alerts.nix": ARCHIVE | {"grafana-alerts"},
    "tests/security_log_archive_test.py": ARCHIVE,
    "tests/security_log_archive_integration.py": ARCHIVE,
    "tests/security_log_archive_scale.py": ARCHIVE,
}
# A check definition is consumed only by that check. CrowdSec definitions and
# Python fixtures select both contracts plus all three external runtime fixtures.
# The deploy-rs and RustDesk greeter checks come from pinned inputs.
for check in (
    CHECKS
    - {"formatting", "cloudflare-metrics", "rustdesk-greeter"}
    - GENERATED_DEPLOY_CHECKS
):
    DEPENDENCIES[f"tests/{check}.nix"] = CROWDSEC if check in CROWDSEC else {check}
for fixture in (
    "http",
    "observability",
    "bouncer_runtime",
    "logs_runtime",
    "appsec_runtime",
):
    DEPENDENCIES[f"tests/crowdsec_{fixture}.py"] = CROWDSEC

PREFIX_DEPENDENCIES = {
    "packages/deployment-record/": {"deployment-provenance", "controlled-deployment"},
    "tests/cloudflare_metrics/": {"cloudflare-metrics"},
    "packages/crowdsec-bouncer/": CROWDSEC | ARCHIVE,
    "packages/crowdsec-observability/": CROWDSEC | ARCHIVE,
    "packages/security-log-archive/": ARCHIVE | EXECUTION | HOST_AUDIT,
    "packages/host-access-audit/": HOST_AUDIT | ARCHIVE,
    "packages/execution-audit/": EXECUTION | ARCHIVE | HOST_AUDIT,
}
# CI control changes are full even if a file extension looks like documentation.
CI_CONTROL = (
    ".github/scripts/",
    ".github/tests/",
    ".github/workflows/flake-check.yml",
    ".github/workflows/affected-checks.yml",
    ".github/workflows/flake-check.yaml",
)


def worker_for(check):
    """Use the same partition for selective scheduling and full Nix discovery."""
    if check == LIFECYCLE:
        return "lifecycle"
    if check in DEPLOYMENT:
        return "deployment"
    if check.endswith("-runtime") or check == "beets-import":
        return "runtime"
    return "grouped"


def make_plan(checks=(), *, full=False, reason="changed files"):
    checks = sorted(CHECKS if full else checks)
    selected = {worker_for(check) for check in checks}
    return {
        "full": full,
        "checks": checks,
        **{worker: full or worker in selected for worker in WORKERS},
        "crowdsec": full or bool(CROWDSEC.intersection(checks)),
        "reason": reason,
    }


def formattable(path):
    # Keep aligned with treefmt.nix. Workflows and lockfiles are excluded.
    if path.startswith(".github/workflows/") or path.endswith(".lock"):
        return False
    return Path(path).suffix in {
        ".nix",
        ".py",
        ".sh",
        ".bash",
        ".json",
        ".md",
        ".yml",
        ".yaml",
    }


def classify(paths):
    checks = set()
    for path in paths:
        if not path or path.startswith("/") or "\\" in path or ".." in path.split("/"):
            return make_plan(full=True, reason="unusable changed path")
        if path == "flake.lock" or path.startswith(CI_CONTROL):
            return make_plan(full=True, reason=f"shared CI/input: {path}")
        if formattable(path):
            checks.add("formatting")
        if path.endswith(".md"):
            # No checks consume Markdown as a runtime input.
            continue
        mapped = DEPENDENCIES.get(path)
        if mapped is None:
            for prefix, dependencies in PREFIX_DEPENDENCIES.items():
                if path.startswith(prefix):
                    mapped = dependencies
                    break
        if mapped is not None:
            checks.update(mapped)
        else:
            return make_plan(full=True, reason=f"unmapped runtime/shared input: {path}")
    # Building the selected checks evaluates their own dependencies. Global
    # output evaluation belongs to full runs, including unknown/shared inputs.
    return make_plan(checks)


def git(*args, repo="."):
    return subprocess.check_output(
        ["git", "-C", str(repo), *args], stderr=subprocess.DEVNULL
    ).decode("utf-8")


def changed_paths(event_name, event, repo="."):
    if event_name == "pull_request":
        base = event["pull_request"]["base"]["sha"]
        head = event["pull_request"]["head"]["sha"]
    elif event_name == "push":
        base, head = event["before"], event["after"]
    else:
        raise ValueError("event requires full coverage")
    for sha in (base, head):
        if not re.fullmatch(r"[0-9a-f]{40}", sha) or sha == "0" * 40:
            raise ValueError("missing or invalid diff endpoint")
        git("cat-file", "-e", f"{sha}^{{commit}}", repo=repo)
    if event_name == "pull_request":
        base = git("merge-base", base, head, repo=repo).strip()
    # Disable rename detection: a rename becomes a deletion and an addition,
    # preserving both dependency sets. NUL delimiters preserve unusual filenames.
    output = git(
        "diff", "--no-renames", "--name-only", "-z", base, head, "--", repo=repo
    )
    return output.rstrip("\0").split("\0") if output else []


def event_plan(event_name, event, repo="."):
    if event_name in {"workflow_dispatch", "schedule"}:
        return make_plan(full=True, reason=event_name)
    if event_name == "pull_request" and (
        event.get("action") in {"ready_for_review", "auto_merge_enabled"}
        or event.get("pull_request", {}).get("auto_merge")
    ):
        return make_plan(full=True, reason="merge validation requested")
    try:
        paths = changed_paths(event_name, event, repo)
        if event_name == "pull_request" and event.get("action") == "synchronize":
            # The formatter pushes before enabling auto-merge. A matching
            # subject can only increase coverage, never authorize a merge.
            head = event["pull_request"]["head"]["sha"]
            subject = git("log", "-1", "--format=%s", head, repo=repo).strip()
            if subject == "style: automatic formatting by treefmt":
                return make_plan(full=True, reason="formatter push")
    except (KeyError, TypeError, ValueError, OSError, subprocess.SubprocessError):
        return make_plan(full=True, reason="missing/unusable complete diff")
    return classify(paths)


def complete_history(pages):
    """Check paginated API results before treating any attempt as current."""
    runs = [run for page in pages for run in page["workflow_runs"]]
    if (
        not pages
        or any(page.get("total_count") != len(runs) for page in pages)
        or len({run["id"] for run in runs}) != len(runs)
    ):
        raise ValueError(
            "Incomplete workflow run history. Retry after runs settle or push a new revision."
        )
    return runs


def pr_associations(run):
    """Retain unknown associations so they cannot rule out the target PR."""
    entries = run.get("pull_requests")
    if not isinstance(entries, list):
        return []
    associations = []
    for pr in entries:
        number = pr.get("number") if isinstance(pr, dict) else None
        if type(number) is not int or number < 1:
            associations.append((None, None))
            continue
        base = pr.get("base")
        associations.append(
            (number, base.get("sha") if isinstance(base, dict) else None)
        )
    return associations


def latest_attempt(runs, number, head, base, *, lock_workflow=None, current=None):
    """Rank attempts within one snapshot. A rerun keeps its original run ID."""
    # The PR association can track a newer base. The run name records the
    # original pull_request event, including when the attempt is retried.
    workflow = (
        "Configuration Validation"
        if lock_workflow == "validate-config.yml"
        else "Flake Check"
    )
    title = f"{workflow} {number} @ {base}"
    matches = []
    for run in runs:
        if run["event"] != "pull_request" or run["head_sha"] != head:
            continue
        # Only a known different snapshot can be excluded before ranking.
        # A missing or legacy title could hide a newer retry of this PR.
        name = run.get("display_title") or ""
        if name != title:
            if isinstance(name, str) and re.fullmatch(
                rf"{workflow} [1-9][0-9]* @ [0-9a-f]{{40}}", name
            ):
                continue
            prs = pr_associations(run)
            if prs and all(pr not in (None, number) for pr, _ in prs):
                continue
        if current is not None:
            if str(run["id"]) == current:
                continue
            # First attempts waiting behind the classifier have no result yet.
            if run["run_attempt"] == 1 and run["status"] in {
                "queued",
                "pending",
                "waiting",
                "requested",
            }:
                continue
        # A queued retry may still show its previous attempt's start time.
        if run["run_attempt"] > 1 and run["status"] != "completed":
            return {"status": "pending"}
        matches.append(run)

    if not matches:
        return None
    if len(matches) > 1:
        try:
            matches.sort(
                key=lambda run: datetime.strptime(
                    run["run_started_at"], "%Y-%m-%dT%H:%M:%SZ"
                )
            )
        except (KeyError, TypeError, ValueError):
            return None
        if matches[-1]["run_started_at"] == matches[-2]["run_started_at"]:
            return None
    latest = matches[-1]
    if latest.get("display_title") != title:
        return {"status": "pending"}
    # Lock polling also requires a native PR association for both workflows.
    if lock_workflow and (number, base) not in pr_associations(latest):
        return {"status": "pending"}
    return {key: latest[key] for key in ("id", "run_attempt", "status", "conclusion")}


def previous_full_run(pr):
    """Only reuse both gates from the latest attempt on this exact PR snapshot."""
    repo = os.environ["GITHUB_REPOSITORY"]
    head = pr["head"]["sha"]

    def api(path):
        return json.loads(
            subprocess.check_output(
                ["gh", "api", f"repos/{repo}/actions/{path}"], timeout=30
            )
        )

    try:
        runs = api(
            f"workflows/flake-check.yml/runs?head_sha={head}&event=pull_request&per_page=100"
        )
        # A retry could be on another page. Fall back to fresh work on a partial list.
        latest = latest_attempt(
            complete_history([runs]),
            pr["number"],
            head,
            pr["base"]["sha"],
            current=os.environ["GITHUB_RUN_ID"],
        )
        if (
            not latest
            or latest["status"] != "completed"
            or latest["conclusion"] != "success"
        ):
            return None
        run_id = latest["id"]
        jobs = api(f"runs/{run_id}/attempts/{latest['run_attempt']}/jobs?per_page=100")
        passed = {job["name"] for job in jobs["jobs"] if job["conclusion"] == "success"}
        if {"flake-check", "full-suite"} <= passed:
            return run_id
    except (KeyError, TypeError, ValueError, OSError, subprocess.SubprocessError):
        print("Unable to verify prior validation, continuing with fresh work.")
    return None


def validate_plan(plan):
    for key in PLAN_FLAGS:
        if type(plan.get(key)) is not bool:
            raise ValueError(f"missing/invalid plan field: {key}")
    checks = plan.get("checks")
    if not isinstance(checks, list) or any(
        not isinstance(check, str) or check not in CHECKS for check in checks
    ):
        raise ValueError("invalid selected checks")
    expected = make_plan(checks, full=plan["full"])
    for key in ("checks", *WORKERS, "crowdsec"):
        if plan[key] != expected[key]:
            raise ValueError(f"inconsistent plan: {key}")


def gate_errors(needs, *, require_full=False, attempt=None):
    classifier = needs.get("classify", {})
    if classifier.get("result") != "success":
        return ["classifier did not succeed"]
    try:
        plan = json.loads(classifier.get("outputs", {}).get("plan", ""))
        validate_plan(plan)
    except (ValueError, TypeError, AttributeError):
        return ["classifier returned an invalid plan"]
    if require_full and not plan["full"]:
        return ["full suite was not selected"]
    reused = classifier["outputs"].get("reused")
    if reused and (not plan["full"] or not re.fullmatch(r"[1-9][0-9]*", reused)):
        return ["invalid full validation reference"]
    # Retrying only failed jobs can retain an older worker success even
    # after a newer run failed that worker on the same PR snapshot.
    if (
        plan["full"]
        and not reused
        and attempt not in (None, "1")
        and plan.get("attempt") != attempt
    ):
        return ["Full validation requires a fresh plan. Choose Re-run all jobs."]
    # A fresh classification on a retry never selects reuse.
    if reused and attempt != "1":
        return ["Cannot reuse validation on a retry. Choose Re-run all jobs."]
    errors = []
    for job in WORKERS:
        expected = "success" if plan[job] and not reused else "skipped"
        actual = needs.get(job, {}).get("result", "missing")
        if actual != expected:
            errors.append(f"{job}: expected {expected}, got {actual}")
    return errors


def nix(*args):
    """Capture Nix diagnostics and pass them through the existing redactor."""
    redactor = Path(__file__).with_name("redact-secrets.sh")
    with tempfile.TemporaryFile() as diagnostics:
        try:
            result = subprocess.run(
                ["nix", *args],
                stdout=subprocess.PIPE,
                stderr=diagnostics,
                timeout=60 * 60,
                check=False,
            )
        except subprocess.TimeoutExpired:
            result = None
        diagnostics.seek(0)
        subprocess.run(["bash", str(redactor)], stdin=diagnostics, check=True)
    if result is None or result.returncode:
        raise RuntimeError("Nix command failed or timed out; see redacted diagnostics")
    return result.stdout.decode("utf-8")


def worker_checks(plan, worker):
    validate_plan(plan)
    if worker not in BUILD_WORKERS or not plan[worker]:
        raise ValueError(f"unexpected build worker: {worker}")
    if plan["full"]:
        # Build future declarations too, without editing a workflow step list.
        checks = json.loads(
            nix("eval", "--json", f".#checks.{SYSTEM}", "--apply", "builtins.attrNames")
        )
        if (
            not isinstance(checks, list)
            or not checks
            or any(
                not isinstance(check, str) or not re.fullmatch(r"[A-Za-z0-9_-]+", check)
                for check in checks
            )
        ):
            raise ValueError("invalid declared check inventory")
    else:
        checks = plan["checks"]
    assigned = sorted(check for check in checks if worker_for(check) == worker)
    if not assigned:
        raise ValueError(f"no declared checks for selected worker: {worker}")
    return assigned


def prepare_crowdsec():
    outputs = {}
    attributes = {
        "traefik": "nixosConfigurations.blizzard.config.services.traefik.package",
        "bouncer": f"checks.{SYSTEM}.crowdsec-observability.bouncer",
        "alloy": "nixosConfigurations.blizzard.config.services.alloy.package",
        "vlogs": "nixosConfigurations.blizzard.config.services.victorialogs.package",
        "crowdsec": "nixosConfigurations.blizzard.config.services.crowdsec.package",
        "settings": f"checks.{SYSTEM}.crowdsec-observability.runtimeSettings",
    }
    for key, attribute in attributes.items():
        path = nix("build", f".#{attribute}", "--no-link", "--print-out-paths").strip()
        if not re.fullmatch(r"/nix/store/[a-z0-9]{32}-[A-Za-z0-9+._?=-]+", path):
            raise ValueError(f"invalid fixture path: {key}")
        outputs[key] = path
    config = nix(
        "eval",
        "--raw",
        '.#nixosConfigurations.blizzard.config.environment.etc."alloy/crowdsec.alloy".text',
    )
    Path(os.environ["RUNNER_TEMP"], "crowdsec.alloy").write_text(
        config, encoding="utf-8"
    )
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
        for key, path in outputs.items():
            output.write(f"{key}={path}\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "command",
        choices=(
            "latest-run",
            "classify",
            "build",
            "prepare-crowdsec",
            "lifecycle",
            "gate",
        ),
    )
    parser.add_argument(
        "--full", action="store_true", help="Select or require full-suite coverage"
    )
    parser.add_argument(
        "--pr",
        action="store_true",
        help="Check prior PR runs before scheduling workers",
    )
    parser.add_argument("--snapshot", nargs=3, metavar=("PR", "HEAD", "BASE"))
    parser.add_argument(
        "--lock-workflow", choices=("flake-check.yml", "validate-config.yml")
    )
    args = parser.parse_args()
    if args.command == "latest-run":
        if not args.snapshot:
            parser.error("latest-run requires --snapshot PR HEAD BASE")
        number, head, base = args.snapshot
        try:
            runs = complete_history(json.load(sys.stdin))
        except ValueError as error:
            raise SystemExit(str(error)) from error
        print(
            json.dumps(
                latest_attempt(
                    runs,
                    int(number),
                    head,
                    base,
                    lock_workflow=args.lock_workflow,
                )
            )
        )
        return
    if args.command == "classify":
        expected_sha = os.environ.get("EXPECTED_SHA", "")
        if expected_sha and (
            not re.fullmatch(r"[0-9a-f]{40}", expected_sha)
            or expected_sha != os.environ.get("GITHUB_SHA")
        ):
            raise SystemExit(
                "Run does not match the requested revision; request it again"
            )
        event = json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_text())
        plan = (
            make_plan(full=True, reason="full validation workflow")
            if args.full
            else event_plan(os.environ["GITHUB_EVENT_NAME"], event)
        )
        reused = None
        if args.pr:
            pr = event["pull_request"]
            if os.environ["GITHUB_RUN_ATTEMPT"] != "1":
                plan = make_plan(full=True, reason="explicit PR retry")
            elif pr["head"]["repo"]["full_name"] == os.environ["GITHUB_REPOSITORY"]:
                reused = previous_full_run(pr)
                if reused:
                    plan = make_plan(
                        full=True, reason=f"reusing successful PR run {reused}"
                    )
        if plan["full"]:
            plan["attempt"] = os.environ.get("GITHUB_RUN_ATTEMPT", "1")
        encoded = json.dumps(plan, separators=(",", ":"))
        print(encoded)
        if os.environ.get("GITHUB_OUTPUT"):
            with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
                if reused:
                    output.write(f"reused={reused}\n")
                output.write(f"plan={encoded}\n")
                output.writelines(
                    f"{key}={str(plan[key]).lower()}\n" for key in PLAN_FLAGS
                )
        if os.environ.get("GITHUB_STEP_SUMMARY"):
            with open(
                os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8"
            ) as summary:
                summary.write(
                    "## Flake Check selection\n\n"
                    f"- Full suite: {plan['full']} ({plan['reason']})\n"
                    f"- Workers: {', '.join(w for w in WORKERS if plan[w]) or 'none'}\n"
                    f"- Checks: {', '.join(plan['checks']) or 'none'}\n"
                    f"- CrowdSec runtime fixtures: {plan['crowdsec']}\n"
                    "Full runs discover all declared checks at build time.\n"
                )
    elif args.command == "build":
        plan = json.loads(os.environ["PLAN"])
        # GitHub sets GITHUB_JOB to the job ID, including in reusable workflows.
        for check in worker_checks(plan, os.environ["GITHUB_JOB"]):
            print(f"::group::Build {check}", flush=True)
            nix(
                "build", f".#checks.{SYSTEM}.{check}", "--no-link", "--print-build-logs"
            )
            print("::endgroup::", flush=True)
    elif args.command == "prepare-crowdsec":
        prepare_crowdsec()
    elif args.command == "lifecycle":
        nix(
            "build", f".#checks.{SYSTEM}.{LIFECYCLE}", "--no-link", "--print-build-logs"
        )
    else:
        errors = gate_errors(
            json.loads(os.environ["NEEDS"]),
            require_full=args.full,
            attempt=os.environ.get("GITHUB_RUN_ATTEMPT"),
        )
        if errors:
            raise SystemExit("\n".join(errors))
        print("Every selected Flake Check job succeeded.")


if __name__ == "__main__":
    main()
