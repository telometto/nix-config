"""Executable contracts for selective CI, diff retrieval, and gate failures."""

import importlib.util
import json
import os
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
REQUIRED_SETTINGS = json.loads((ROOT / ".github/required-checks.json").read_text())
VALIDATION_GATES = {check["context"] for check in REQUIRED_SETTINGS["checks"]} - {
    "format"
}
SPEC = importlib.util.spec_from_file_location(
    "flake_ci", ROOT / ".github/scripts/flake_ci.py"
)
ci = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(ci)


CLASSIFIER_FLAGS = (
    "full",
    "deployment",
    "runtime",
    "grouped",
    "lifecycle",
    "evaluate",
    "crowdsec",
)


def classifier_mapping(source):
    classify = source.split("\n    classify:\n", 1)[1].split("        steps:", 1)[0]
    outputs = classify.split("        outputs:\n", 1)[1]
    return re.findall(
        r"^            (\w+): \$\{\{ steps\.select\.outputs\.(\w+) \}\}$", outputs, re.M
    )


def classifier_outputs(source, step):
    return {key: step.get(value, "") for key, value in classifier_mapping(source)}


def attempt_history(*, head="a" * 40, base="b" * 40, **retry):
    """Run 7 was retried after run 8 passed on the same PR snapshot."""
    passed = dict(
        id=8,
        event="pull_request",
        head_sha=head,
        display_title=f"Flake Check 42 @ {base}",
        pull_requests=[{"number": 42, "base": {"sha": base}}],
        status="completed",
        conclusion="success",
        run_attempt=1,
        run_started_at="2026-12-20T10:00:00Z",
    )
    later = dict(
        passed,
        id=7,
        run_attempt=2,
        run_started_at="2026-12-20T11:00:00Z",
        conclusion="failure",
    )
    return [passed, later | retry]


def declared_check_names(source):
    block = source.split("checks.${system} = {", 1)[1].split("devShells.", 1)[0]
    declared = set(re.findall(r"^        ([a-z0-9-]+)\s*=", block, re.MULTILINE))
    for names in re.findall(
        r"^        inherit\s+(?:\([^)]*\)\s+)?([^;]+);", block, re.MULTILINE
    ):
        declared.update(re.sub(r"#.*", "", names).split())
    return declared


class CheckDeclarationTests(unittest.TestCase):
    def test_explicit_and_inherited_checks_are_discovered(self):
        for declaration in (
            "        inherit (deployChecks) deploy-schema deploy-activate;",
            "        inherit deploy-schema deploy-activate;",
            """        inherit
          (deployChecks)
          deploy-schema # ignored-comment
          deploy-activate
        ;""",
        ):
            with self.subTest(declaration=declaration):
                source = (
                    """      checks.${system} = {
        formatting = {
          inherit (unrelated) nested-only;
        };
        # commented-check = {};
%s
      };
      devShells.${system} = {
        shell-only = {};
      };
"""
                    % declaration
                )
                self.assertEqual(
                    declared_check_names(source),
                    {"formatting", "deploy-schema", "deploy-activate"},
                )


class SelectionTests(unittest.TestCase):
    def test_snowfall_guest_sources_and_fixtures_run_the_guest_check(self):
        for path in (
            "hosts/snowfall/guest/default.nix",
            "hosts/snowfall/guest/pam_guest_session.c",
            "hosts/snowfall/guest/guest.nft",
            "hosts/snowfall/guest/seed.py",
            "tests/snowfall-guest.nix",
            "tests/snowfall_guest_seed.py",
        ):
            with self.subTest(path=path):
                plan = self.selected(path)
                self.assertFalse(plan["full"])
                self.assertTrue(plan["grouped"])
                self.assertIn("snowfall-guest", ci.worker_checks(plan, "grouped"))
                if path == "hosts/snowfall/guest/default.nix":
                    self.assertIn("sandfly-target", plan["checks"])
                    self.assertTrue(ci.SNOWFALL.issubset(plan["checks"]))
                self.assertFalse(plan["evaluate"])

    def test_signon_runtime_probe_selects_drive_check(self):
        plan = self.selected("tests/google_drive_signon_test.py")
        self.assertEqual(set(plan["checks"]), {"formatting", "google-drive"})

    def test_downloader_changes_select_contract_and_runtime_checks(self):
        common = {"downloader-sandbox", "downloader-sandbox-runtime", "formatting"}
        for path, extra in (
            ("lib/downloader-service-sandbox.nix", set()),
            ("modules/services/qbittorrent.nix", {"microvm-library", "cross-seed"}),
            ("modules/services/sabnzbd.nix", {"microvm-library"}),
        ):
            with self.subTest(path=path):
                plan = self.selected(path)
                self.assertFalse(plan["full"])
                self.assertFalse(plan["evaluate"])
                self.assertEqual(set(plan["checks"]), common | extra)

    def test_prepared_record_changes_retain_preparation_contracts(self):
        for path in (
            "packages/deployment-record/prepare.py",
            "lib/deployment-record.schema.json",
            "tests/deployment_prepare_test.py",
            "tests/deployment_sentinel_test.py",
        ):
            with self.subTest(path=path):
                self.assertIn("controlled-deployment", self.selected(path)["checks"])

    def test_ingress_policy_changes_select_model_and_kernel_checks(self):
        for path in (
            "lib/host-ingress-guard.nix",
            "modules/security/host-ingress.nix",
            "tests/host_ingress_test.py",
        ):
            with self.subTest(path=path):
                self.assertTrue(ci.INGRESS.issubset(self.selected(path)["checks"]))

    def selected(self, *paths):
        plan = ci.classify(paths)
        ci.validate_plan(plan)
        return plan

    def test_docs_only_select_formatting_without_global_evaluation(self):
        plan = self.selected("README.md", "docs/reference-ci.md", "vms/README.md")
        self.assertEqual(plan["checks"], ["formatting"])
        self.assertFalse(plan["evaluate"])
        self.assertFalse(plan["lifecycle"])

    def test_unpackerr_test_selects_only_unpackerr_and_formatting(self):
        plan = self.selected("tests/unpackerr.nix")
        self.assertFalse(plan["full"])
        self.assertEqual(set(plan["checks"]), {"unpackerr", "formatting"})

    def test_actual_pilot_wrapper_and_contract_select_the_same_check(self):
        for path in ("tests/actual-pilot-check.nix", "tests/actual-pilot.nix"):
            with self.subTest(path=path):
                plan = self.selected(path)
                self.assertFalse(plan["full"])
                self.assertEqual(set(plan["checks"]), {"actual-pilot", "formatting"})

    def test_mapped_nix_changes_evaluate_only_selected_check_dependencies(self):
        for path in (
            "tests/role-defaults.nix",
            "tests/beets-import.nix",
            "tests/microvm-library.nix",
            "vms/jellyfin.nix",
        ):
            with self.subTest(path=path):
                plan = self.selected(path)
                self.assertFalse(plan["full"])
                self.assertFalse(plan["evaluate"])
                self.assertIn("formatting", plan["checks"])

    def test_merge_requests_select_full_suite_without_needing_diff_history(self):
        for event in (
            {"action": "ready_for_review", "pull_request": {}},
            {"action": "auto_merge_enabled", "pull_request": {}},
            {
                "action": "synchronize",
                "pull_request": {"auto_merge": {"enabled_by": {}}},
            },
        ):
            with self.subTest(event=event):
                plan = ci.event_plan("pull_request", event)
                self.assertTrue(plan["full"])
                self.assertTrue(plan["lifecycle"])
                self.assertEqual(plan["reason"], "merge validation requested")

    def test_reviewed_snowfall_paths_keep_all_host_consumers_without_vm_boots(self):
        for path in (
            "hosts/snowfall/packages.nix",
            "home/overrides/user/zeno-snowfall.nix",
        ):
            with self.subTest(path=path):
                plan = self.selected(path)
                self.assertEqual(
                    set(plan["checks"]),
                    {
                        "libvirt-firmware",
                        "sandfly-target",
                        "user-accounts",
                        "victoriametrics",
                        "package-scopes",
                        "yubikey",
                        "formatting",
                    },
                )
                self.assertFalse(plan["full"])
                self.assertFalse(plan["lifecycle"])
                self.assertFalse(plan["evaluate"])
        self.assertTrue(
            self.selected("hosts/snowfall/new-auto-loaded-file.nix")["full"]
        )

    def test_archive_paths_select_both_durability_and_runtime_checks(self):
        for path in (
            "packages/security-log-archive/model.py",
            "dashboards/host/blizzard/service-access-audit.json",
            "tests/service-access-audit.nix",
            "tests/service-access-audit-frames.nix",
            "tests/service_access_audit_frames.cjs",
            "tests/service_access_audit_test.py",
            "tests/service_access_audit_runtime.py",
            "tests/security_log_archive_test.py",
            "modules/services/security-log-archive.nix",
            "lib/security-log-archive-alerts.nix",
        ):
            with self.subTest(path=path):
                plan = self.selected(path)
                self.assertTrue(ci.ARCHIVE.issubset(plan["checks"]))
                self.assertFalse(plan["full"])
                self.assertFalse(plan["evaluate"])

    def test_execution_changes_keep_archive_normalization_coverage(self):
        for path in (
            "modules/security/execution-audit.nix",
            "packages/execution-audit/audit.py",
            "tests/execution_audit_test.py",
            "packages/security-log-archive/model.py",
        ):
            with self.subTest(path=path):
                self.assertTrue(
                    (ci.EXECUTION | ci.ARCHIVE).issubset(self.selected(path)["checks"])
                )

    def test_crowdsec_producer_changes_retain_archive_contracts(self):
        for path in (
            "packages/crowdsec-bouncer/telemetry.go",
            "packages/crowdsec-observability/alerts.py",
            "hosts/blizzard/security/crowdsec.nix",
        ):
            with self.subTest(path=path):
                self.assertTrue(ci.ARCHIVE.issubset(self.selected(path)["checks"]))

    def test_kwallet_paths_select_handoff_and_enrollment_checks(self):
        for path in (
            "modules/security/kwallet-tpm.nix",
            "packages/kwallet-tpm/default.nix",
            "packages/kwallet-tpm/pam_kwallet_tpm.c",
            "packages/kwallet-tpm/enroll.py",
            "tests/kwallet-tpm.nix",
            "tests/kwallet_tpm_test.py",
            "tests/kwallet_tpm_pam_fixture.c",
        ):
            with self.subTest(path=path):
                plan = self.selected(path)
                expected = (
                    {"kwallet-tpm"}
                    if path.endswith(".c")
                    else {"kwallet-tpm", "formatting"}
                )
                self.assertEqual(set(plan["checks"]), expected)
                self.assertFalse(plan["evaluate"])
                self.assertFalse(plan["full"])

    def test_mapped_python_and_fixtures_avoid_global_evaluation(self):
        for path in (
            "modules/services/scripts/cloudflare_metrics.py",
            "tests/cloudflare_metrics/fixtures/state_v1.json",
        ):
            with self.subTest(path=path):
                plan = self.selected(path)
                self.assertEqual(
                    set(plan["checks"]), {"cloudflare-metrics", "formatting"}
                )
                self.assertFalse(plan["full"])
                self.assertFalse(plan["evaluate"])

    def test_alert_inputs_keep_grafana_and_their_own_contracts(self):
        for path, consumers in {
            "hosts/blizzard/monitoring/cloudflare-alerts.nix": {"cloudflare-metrics"},
            "hosts/blizzard/monitoring/crowdsec-alerts.nix": ci.CROWDSEC,
            "lib/security-log-archive-alerts.nix": ci.ARCHIVE,
            "modules/services/security-log-archive.nix": ci.ARCHIVE | ci.HOST_AUDIT,
            "modules/services/blackbox.nix": {"blackbox-observability"},
            "hosts/blizzard/monitoring/blackbox.nix": {"blackbox-observability"},
        }.items():
            with self.subTest(path=path):
                plan = self.selected(path)
                self.assertFalse(plan["evaluate"])
                self.assertFalse(plan["full"])
                self.assertEqual(
                    set(plan["checks"]), consumers | {"grafana-alerts", "formatting"}
                )

    def test_deployment_schema_keeps_full_runtime_evaluation(self):
        plan = self.selected("lib/deployment-record.schema.json")
        self.assertTrue(plan["full"])
        self.assertTrue(plan["evaluate"])
        self.assertIn("deployment-provenance", plan["checks"])

    def test_mixed_changes_union_requirements(self):
        plan = self.selected(
            "vms/matrix-storage.nix", "tests/crowdsec_http.py", "README.md"
        )
        self.assertFalse(plan["evaluate"])
        self.assertTrue(plan["crowdsec"])
        self.assertEqual(set(plan["checks"]), ci.MATRIX | ci.CROWDSEC | {"formatting"})

    def test_shared_and_unknown_inputs_require_full(self):
        for path in (
            "flake.lock",
            "flake.nix",
            "treefmt.nix",
            "system-loader.nix",
            "lib/traefik.nix",
            "lib/microvm-install-services.nix",
            "lib/physical-hosts.json",
            "lib/host-configurations.nix",
            "vms/validate-vm-outputs.nix",
            "vms/base.nix",
            "modules/core/users.nix",
            "home/programs/fastfetch.nix",
            "hosts/kaizer/kwallet-tpm.nix",
            "hosts/blizzard/security/host-access-audit.nix",
            "hosts/snowfall/host-access-audit.nix",
            "hosts/blizzard/monitoring/service-access-audit.nix",
            "hosts/blizzard/monitoring/security-log-archive.nix",
            "hosts/snowfall/security-log-archive.nix",
            "hosts/blizzard/services/media.nix",
            "modules/services/prometheus.nix",
            "modules/services/cloudflare-metrics.nix",
            "modules/services/grafana.nix",
            "modules/services/traefik.nix",
            "tests/new-test.py",
            ".github/scripts/flake_ci.py",
            ".github/tests/test_flake_ci.py",
            ".github/workflows/flake-check.yml",
            ".github/workflows/affected-checks.yml",
            "assets/runtime.conf",
            "../README.md",
            "unmapped\nfile.py",
        ):
            with self.subTest(path=path):
                plan = self.selected(path)
                self.assertTrue(plan["full"])
                self.assertTrue(plan["evaluate"])
                self.assertTrue(plan["lifecycle"])
                self.assertTrue(plan["crowdsec"])

    def test_architecture_inventory_definition_selects_its_check(self):
        for path in (
            "tests/architecture-inventory.nix",
            "tests/architecture-inventory-check.nix",
            "tests/host_workflows.py",
        ):
            with self.subTest(path=path):
                plan = self.selected(path)
                self.assertEqual(
                    set(plan["checks"]), {"architecture-inventory", "formatting"}
                )
                self.assertFalse(plan["evaluate"])
                self.assertFalse(plan["full"])

    def test_crowdsec_inputs_select_runtime_fixtures(self):
        for path in (
            "packages/crowdsec-bouncer/attribution.patch",
            "packages/crowdsec-observability/alerts.py",
            "tests/crowdsec_logs_runtime.py",
            "tests/crowdsec-observability.nix",
        ):
            plan = self.selected(path)
            self.assertTrue(plan["crowdsec"])
            self.assertTrue(ci.CROWDSEC.issubset(plan["checks"]))

    def test_crowdsec_configuration_includes_publication_and_matrix(self):
        plan = self.selected("hosts/blizzard/security/crowdsec.nix")
        self.assertTrue((ci.CROWDSEC | ci.MATRIX).issubset(plan["checks"]))

    def test_real_jellyfin_settings_require_global_evaluation(self):
        plan = self.selected("vms/jellyfin-settings.nix")
        self.assertTrue(plan["full"])
        self.assertTrue(plan["evaluate"])

    def test_jellyfin_builds_both_contracts(self):
        plan = self.selected("vms/jellyfin.nix")
        self.assertTrue(ci.JELLYFIN.issubset(plan["checks"]))
        self.assertFalse(plan["evaluate"])

    def test_lifecycle_definition_selects_both_runners(self):
        plan = self.selected("tests/microvm-lifecycle.nix")
        self.assertTrue(plan["lifecycle"])
        self.assertTrue(plan["grouped"])
        self.assertFalse(plan["evaluate"])
        self.assertEqual(set(plan["checks"]), {"formatting", ci.LIFECYCLE})

    def test_sandfly_checks_select_their_consumers(self):
        for path in (
            "tests/sandfly-ssh-test.py",
            "tests/sandfly-ssh-validator-test.py",
            "tests/sandfly-firewall-test.py",
        ):
            with self.subTest(path=path):
                plan = self.selected(path)
                self.assertEqual(set(plan["checks"]), {"formatting", "sandfly-target"})
                self.assertFalse(plan["evaluate"])
                self.assertFalse(plan["full"])
        plan = self.selected("tests/sandfly-runtime.nix")
        self.assertEqual(set(plan["checks"]), {"formatting", "sandfly-runtime"})
        self.assertFalse(plan["evaluate"])
        self.assertFalse(plan["full"])

    def test_full_workers_build_every_declared_and_future_check_once(self):
        declared = declared_check_names((ROOT / "flake.nix").read_text())
        declared.update({"future-contract", "future-runtime"})
        plan = ci.make_plan(full=True)
        self.assertTrue(all(plan[job] for job in ci.WORKERS))
        built = {}
        for job in ("deployment", "runtime", "grouped", "lifecycle"):
            command = "lifecycle" if job == "lifecycle" else "build"
            with (
                patch.dict(os.environ, PLAN=json.dumps(plan), GITHUB_JOB=job),
                patch.object(sys, "argv", ["flake_ci.py", command]),
                patch.object(
                    ci, "nix", return_value=json.dumps(sorted(declared))
                ) as nix,
                patch("builtins.print"),
            ):
                ci.main()
            built[job] = [
                call.args[1].removeprefix(f".#checks.{ci.SYSTEM}.")
                for call in nix.call_args_list
                if call.args[0] == "build"
            ]
        self.assertCountEqual(
            [check for checks in built.values() for check in checks], declared
        )
        self.assertEqual(built["lifecycle"], [ci.LIFECYCLE])
        self.assertCountEqual(
            built["deployment"],
            [
                "deploy-activate",
                "deploy-schema",
                "controlled-deployment",
                "deployment-provenance",
            ],
        )
        self.assertCountEqual(
            built["runtime"],
            [check for check in declared if check.endswith("-runtime")]
            + ["beets-import"],
        )
        self.assertTrue((ci.CROWDSEC | {"future-contract"}) <= set(built["grouped"]))

    def test_selective_workers_build_only_their_own_checks(self):
        cases = (
            (["README.md"], {"grouped": ["formatting"]}),
            (
                ["tests/beets-import.nix"],
                {"runtime": ["beets-import"], "grouped": ["formatting"]},
            ),
            (
                ["tests/deployment_prepare_test.py", "tests/sandfly-runtime.nix"],
                {
                    "deployment": ["controlled-deployment"],
                    "runtime": ["sandfly-runtime"],
                    "grouped": ["formatting"],
                },
            ),
        )
        for paths, expected in cases:
            with (
                self.subTest(paths=paths),
                patch.object(ci, "nix", side_effect=AssertionError),
            ):
                plan = self.selected(*paths)
                selected = {job for job in ci.WORKERS if plan[job]}
                self.assertEqual(selected, set(expected))
                for job in selected:
                    self.assertEqual(ci.worker_checks(plan, job), expected[job])

    def test_build_rejects_unselected_unknown_or_empty_worker(self):
        for job in ("deployment", "runtime", "lifecycle", "evaluate", "unknown"):
            with self.subTest(job=job), self.assertRaises(ValueError):
                ci.worker_checks(self.selected("README.md"), job)
        with patch.object(ci, "nix", return_value='["formatting"]'):
            with self.assertRaises(ValueError):
                ci.worker_checks(ci.make_plan(full=True), "runtime")

    def test_selective_builds_do_not_discover_unselected_outputs(self):
        plan = self.selected("tests/crowdsec_http.py")
        with patch.object(
            ci, "nix", side_effect=AssertionError("unnecessary evaluation")
        ):
            self.assertEqual(
                set(ci.worker_checks(plan, "grouped")), ci.CROWDSEC | {"formatting"}
            )

    def test_manual_nightly_and_missing_event_history_are_full(self):
        for event_name in (
            "workflow_dispatch",
            "schedule",
            "push",
            "pull_request",
            "unknown",
        ):
            self.assertTrue(ci.event_plan(event_name, {})["full"])

    def test_no_changed_files_can_skip_all_workers(self):
        plan = self.selected()
        self.assertFalse(any(plan[worker] for worker in ci.WORKERS))

    def test_exact_mappings_exist_and_reference_declared_checks(self):
        for path, checks in ci.DEPENDENCIES.items():
            with self.subTest(path=path):
                self.assertTrue((ROOT / path).is_file(), path)
                self.assertTrue(checks <= ci.CHECKS)
        source = (ROOT / "flake.nix").read_text()
        declared = declared_check_names(source)
        self.assertTrue(ci.CHECKS <= declared, ci.CHECKS - declared)


class GateTests(unittest.TestCase):
    GATE_JOBS = ("flake-check", "coverage-result")

    def test_required_checks_are_strict_and_bound_to_github_actions(self):
        self.assertEqual(set(REQUIRED_SETTINGS), {"strict", "checks"})
        self.assertIs(REQUIRED_SETTINGS["strict"], True)
        self.assertCountEqual(
            REQUIRED_SETTINGS["checks"],
            [
                {"context": "format", "app_id": 15368},
                {"context": "flake-check", "app_id": 15368},
                {"context": "full-suite", "app_id": 15368},
            ],
        )

    def needs(self, plan):
        return {
            "classify": {"result": "success", "outputs": {"plan": json.dumps(plan)}},
            **{
                job: {"result": "success" if plan[job] else "skipped"}
                for job in ci.WORKERS
            },
        }

    def test_both_workflow_gates_wait_for_all_five_independent_workers(self):
        source = (ROOT / ".github/workflows/flake-check.yml").read_text()
        workers = {"evaluate", "deployment", "runtime", "grouped", "lifecycle"}
        self.assertEqual(set(ci.WORKERS), workers)
        for job in workers:
            self.assertIn(f"{job}: ${{{{ steps.select.outputs.{job} }}}}", source)
            self.assertIn(
                f"    {job}:\n        needs: classify\n"
                f"        if: needs.classify.outputs.{job} == 'true'",
                source,
            )
        for gate in self.GATE_JOBS:
            block = source.split(f"\n    {gate}:\n", 1)[1].split("        steps:", 1)[0]
            jobs = re.search(r"needs: \[([^\]]+)\]", block)[1].split(", ")
            self.assertEqual(set(jobs), {"classify", *workers})
            self.assertIn("if: always()", block)

    def check_workflow_steps(self, source):
        # Inspect the individual step, so another step's condition cannot
        # hide a skipped command. The classifier runs without a YAML package.
        def job_steps(job):
            rest = source.split(f"\n    {job}:\n", 1)[1]
            block = re.split(r"^    \S", rest, maxsplit=1, flags=re.M)[0]
            self.assertNotIn("continue-on-error:", block)
            header, steps = block.split("\n        steps:\n", 1)
            if job in self.GATE_JOBS:
                self.assertIn("        if: always()", header.splitlines(), job)
            return steps

        def required(job, command, condition=None):
            steps = job_steps(job)
            matches = [
                step
                for step in re.split(r"^            - ", steps, flags=re.M)
                if (
                    f"              run: {command}" in step.splitlines()
                    or f"                  {command}" in step.splitlines()
                )
            ]
            self.assertEqual(len(matches), 1, job)
            conditions = re.findall(r"^ *if: *(.*)$", matches[0], re.M)
            self.assertEqual(conditions, [condition] if condition else [], job)
            return matches[0]

        self.assertCountEqual(
            classifier_mapping(source),
            [(key, key) for key in ("plan", *CLASSIFIER_FLAGS, "reused")],
        )

        cli = "python3 -B .github/scripts/flake_ci.py"
        for gate in self.GATE_JOBS:
            commands = re.findall(r"^ +(?:- )?run: (.+)$", job_steps(gate), re.M)
            self.assertEqual(len(commands), 1, gate)
            self.assertTrue(commands[0].startswith(f"{cli} gate "), gate)
            required(gate, commands[0])

        crowdsec = "needs.classify.outputs.crowdsec == 'true'"
        steps = job_steps("grouped")
        previous = steps.index(f"run: {cli} build")
        prepare = required("grouped", f"{cli} prepare-crowdsec", crowdsec)
        self.assertLess(previous, steps.index(prepare))
        previous = steps.index(prepare)
        for command in (
            '    kill "$SSH_AGENT_PID" || true',
            r'''printf 'SSH_AUTH_SOCK=\nSSH_AGENT_PID=\n' >> "$GITHUB_ENV"''',
            "env -u SSH_AUTH_SOCK -u SSH_AGENT_PID python3 tests/crowdsec_bouncer_runtime.py "
            '--traefik "$TRAEFIK/bin/traefik" --plugin "$BOUNCER"',
            "env -u SSH_AUTH_SOCK -u SSH_AGENT_PID python3 tests/crowdsec_logs_runtime.py "
            '--alloy "$ALLOY/bin/alloy" --victorialogs "$VICTORIALOGS/bin/victoria-logs" '
            '--config "$RUNNER_TEMP/crowdsec.alloy" --settings "$SETTINGS"',
            "env -u SSH_AUTH_SOCK -u SSH_AGENT_PID python3 tests/crowdsec_appsec_runtime.py "
            '--package "$CROWDSEC" --settings "$SETTINGS"',
        ):
            required("grouped", command, crowdsec)
            position = steps.index(command)
            self.assertLess(previous, position)
            previous = position

        required("lifecycle", f"{cli} lifecycle")
        required("evaluate", "bash .github/scripts/evaluate-flake-outputs.sh")
        build = required("grouped", f"{cli} build")
        self.assertEqual(build.splitlines()[0], "&build-checks")
        self.assertIn(
            "              env:\n"
            "                  PLAN: ${{ needs.classify.outputs.plan }}\n",
            build,
        )
        for worker in ("deployment", "runtime"):
            steps = job_steps(worker)
            self.assertEqual(steps.splitlines().count("            - *build-checks"), 1)

    def test_worker_contract_rejects_missing_or_miswired_crowdsec_output(self):
        source = (ROOT / ".github/workflows/flake-check.yml").read_text()
        output = "            crowdsec: ${{ steps.select.outputs.crowdsec }}\n"
        for replacement in (
            "",
            "            crowdsec: ${{ steps.select.outputs.full }}\n",
        ):
            with (
                self.subTest(replacement=replacement),
                self.assertRaises(AssertionError),
            ):
                self.check_workflow_steps(source.replace(output, replacement))

    def test_required_worker_commands_run_and_propagate_failures(self):
        source = (ROOT / ".github/workflows/flake-check.yml").read_text()
        self.check_workflow_steps(source)
        condition = "if: needs.classify.outputs.crowdsec == 'true'"
        for match in re.finditer(re.escape(condition), source):
            with self.subTest(offset=match.start()), self.assertRaises(AssertionError):
                self.check_workflow_steps(
                    source[: match.start()] + "if: false" + source[match.end() :]
                )
        for command in re.findall(
            r"^ +env -u .*crowdsec_.*_runtime\.py .*$", source, re.M
        ):
            with self.subTest(command=command), self.assertRaises(AssertionError):
                self.check_workflow_steps(source.replace(command, command + " || true"))
        for option in ("if: false", "continue-on-error: true"):
            with self.subTest(option=option):
                run = "              run: python3 -B .github/scripts/flake_ci.py build"
                disabled = source.replace(run, f"              {option}\n{run}")
                with self.assertRaises(AssertionError):
                    self.check_workflow_steps(disabled)

    def test_gate_steps_cannot_skip_or_ignore_failures(self):
        source = (ROOT / ".github/workflows/flake-check.yml").read_text()
        self.check_workflow_steps(source)
        run = "              run: python3 -B .github/scripts/flake_ci.py gate "
        for gate in self.GATE_JOBS:
            start = source.index(f"\n    {gate}:\n")
            index = source.index(run, start)
            for option in ("if: false", "continue-on-error: true"):
                with self.subTest(gate=gate, option=option):
                    disabled = (
                        source[:index] + f"              {option}\n" + source[index:]
                    )
                    with self.assertRaises(AssertionError):
                        self.check_workflow_steps(disabled)

    def test_full_targeted_and_noop_expected_results_succeed(self):
        for plan in (
            ci.make_plan(full=True),
            ci.classify(["README.md"]),
            ci.classify([]),
        ):
            self.assertEqual(ci.gate_errors(self.needs(plan)), [])

    def test_full_gate_rejects_successful_partial_and_noop_plans(self):
        for plan in (ci.classify(["README.md"]), ci.classify([])):
            with self.subTest(plan=plan):
                self.assertTrue(ci.gate_errors(self.needs(plan), require_full=True))
        self.assertEqual(
            ci.gate_errors(self.needs(ci.make_plan(full=True)), require_full=True), []
        )

    def test_full_gate_rejects_failed_cancelled_or_skipped_selected_work(self):
        for job in ("classify", *ci.WORKERS):
            for result in ("failure", "cancelled", "skipped"):
                with self.subTest(job=job, result=result):
                    needs = self.needs(ci.make_plan(full=True))
                    needs[job]["result"] = result
                    self.assertTrue(ci.gate_errors(needs, require_full=True))

    def test_cli_full_gate_cannot_be_satisfied_by_successful_affected_checks(self):
        for plan, expected_code in (
            (ci.classify(["README.md"]), 1),
            (ci.make_plan(full=True), 0),
        ):
            with self.subTest(plan=plan):
                result = subprocess.run(
                    [
                        sys.executable,
                        "-B",
                        str(ROOT / ".github/scripts/flake_ci.py"),
                        "gate",
                        "--full",
                    ],
                    env=os.environ
                    | {
                        "NEEDS": json.dumps(self.needs(plan)),
                        "GITHUB_RUN_ATTEMPT": "1",
                    },
                    capture_output=True,
                )
                self.assertEqual(result.returncode, expected_code, result.stderr)

    def test_selected_skips_failures_cancellations_and_missing_jobs_fail(self):
        for job in ci.WORKERS:
            for result in ("skipped", "failure", "cancelled", "missing"):
                with self.subTest(job=job, result=result):
                    needs = self.needs(ci.make_plan(full=True))
                    if result == "missing":
                        del needs[job]
                    else:
                        needs[job]["result"] = result
                    self.assertTrue(ci.gate_errors(needs))

    def test_classifier_non_success_always_fails(self):
        for result in ("failure", "skipped", "cancelled", "missing"):
            needs = self.needs(ci.classify([]))
            needs["classify"]["result"] = result
            self.assertTrue(ci.gate_errors(needs))

    def test_malformed_and_inconsistent_plans_fail(self):
        for encoded in ("", "{}", "null", "[]", '{"grouped":"false"}'):
            needs = self.needs(ci.classify([]))
            needs["classify"]["outputs"]["plan"] = encoded
            self.assertTrue(ci.gate_errors(needs))
        for worker in ci.WORKERS:
            plan = ci.make_plan(full=True)
            plan[worker] = False
            self.assertTrue(ci.gate_errors(self.needs(plan)))

    def test_unselected_worker_must_skip(self):
        needs = self.needs(ci.classify([]))
        needs["lifecycle"]["result"] = "success"
        self.assertTrue(ci.gate_errors(needs))


class DiffIsolationTests(unittest.TestCase):
    def test_diff_fixture_leaves_callers_repository_untouched(self):
        with tempfile.TemporaryDirectory() as tmp:
            outer = Path(tmp)
            env = {
                "PATH": os.environ["PATH"],
                "HOME": tmp,
                "GIT_CONFIG_NOSYSTEM": "1",
                "GIT_CONFIG_GLOBAL": os.devnull,
            }

            def git(*args):
                return subprocess.check_output(["git", "-C", tmp, *args], env=env)

            git("init", "-q")
            git("config", "user.name", "Outer fixture")
            git("config", "user.email", "outer")
            git("config", "commit.gpgsign", "true")
            git("config", "gpg.program", "false")
            git("commit", "--no-gpg-sign", "--allow-empty", "-qm", "baseline")
            (outer / "pending").write_text("staged")
            git("add", "pending")
            (outer / "pending").write_text("unstaged")

            def state():
                return (
                    git("config", "--local", "--list"),
                    git("rev-parse", "HEAD"),
                    git("ls-files", "--stage"),
                    git("status", "--porcelain"),
                    (outer / "pending").read_text(),
                )

            before = state()
            env.update(
                GIT_DIR=str(outer / ".git"),
                GIT_COMMON_DIR=str(outer / ".git"),
                GIT_WORK_TREE=tmp,
                GIT_INDEX_FILE=str(outer / ".git/index"),
            )
            with patch.dict(os.environ, env, clear=True):
                result = DiffTests(
                    "test_formatter_push_promotes_even_a_mapped_pr_diff"
                ).run()
                self.assertEqual(dict(os.environ), env)
            self.assertEqual(state(), before)
            self.assertTrue(result.wasSuccessful(), result.errors + result.failures)


class DiffTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.repo = Path(self.temp.name)
        # Scope every Git invocation, including the classifier and its CLI.
        environment = patch.dict(
            os.environ,
            PATH=os.environ["PATH"],
            HOME=self.temp.name,
            GIT_CONFIG_NOSYSTEM="1",
            GIT_CONFIG_GLOBAL=os.devnull,
            clear=True,
        )
        environment.start()
        self.addCleanup(environment.stop)
        self.git("init", "-q")
        self.git("config", "user.email", "ci-test@example.invalid")
        self.git("config", "user.name", "CI test")
        self.write("README.md", "initial")
        self.initial = self.commit()
        self.git("branch", "base")

    def git(self, *args):
        return (
            subprocess.check_output(
                ["git", "-C", str(self.repo), *args], stderr=subprocess.DEVNULL
            )
            .decode()
            .strip()
        )

    def write(self, path, text):
        target = self.repo / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(text)

    def commit(self):
        self.git("add", "-A")
        self.git("commit", "--no-gpg-sign", "-qm", "fixture")
        return self.git("rev-parse", "HEAD")

    def test_formatter_push_promotes_even_a_mapped_pr_diff(self):
        self.write("README.md", "formatted")
        head = self.commit()
        event = {
            "action": "synchronize",
            "pull_request": {"base": {"sha": self.initial}, "head": {"sha": head}},
        }
        self.assertFalse(ci.event_plan("pull_request", event, self.repo)["full"])
        source = (ROOT / ".github/workflows/auto-format.yml").read_text()
        subject = re.search(r'git commit -m "([^"]+)"', source)[1]
        self.git("commit", "--no-gpg-sign", "--amend", "-qm", subject)
        event["pull_request"]["head"]["sha"] = self.git("rev-parse", "HEAD")
        self.assertTrue(ci.event_plan("pull_request", event, self.repo)["full"])

    def test_push_covers_every_commit_and_deleted_inputs(self):
        self.write("tests/crowdsec_http.py", "one")
        self.commit()
        (self.repo / "README.md").unlink()
        self.write("vms/matrix-storage.nix", "two")
        head = self.commit()
        paths = ci.changed_paths(
            "push", {"before": self.initial, "after": head}, self.repo
        )
        self.assertEqual(
            set(paths),
            {"README.md", "tests/crowdsec_http.py", "vms/matrix-storage.nix"},
        )
        self.assertTrue(ci.classify(paths)["crowdsec"])

    def test_pr_uses_merge_base_and_complete_branch_diff(self):
        self.write("tests/crowdsec_http.py", "one")
        self.commit()
        self.write("vms/matrix-storage.nix", "two")
        head = self.commit()
        self.git("checkout", "-q", "base")
        self.write("flake.lock", "base-only change")
        base = self.commit()
        event = {"pull_request": {"base": {"sha": base}, "head": {"sha": head}}}
        paths = ci.changed_paths("pull_request", event, self.repo)
        self.assertEqual(
            set(paths), {"tests/crowdsec_http.py", "vms/matrix-storage.nix"}
        )
        self.assertFalse(ci.event_plan("pull_request", event, self.repo)["full"])

    def test_rename_preserves_both_dependency_sets(self):
        old = "tests/cloudflare_metrics/test_original.py"
        new = "tests/crowdsec_http.py"
        self.write(old, "same content")
        base = self.commit()
        (self.repo / old).rename(self.repo / new)
        head = self.commit()
        paths = ci.changed_paths("push", {"before": base, "after": head}, self.repo)
        self.assertEqual(set(paths), {old, new})
        plan = ci.classify(paths)
        self.assertTrue((ci.CROWDSEC | {"cloudflare-metrics"}).issubset(plan["checks"]))

    def test_deletion_of_nix_input_retains_affected_checks(self):
        path = "vms/jellyfin.nix"
        self.write(path, "{}")
        base = self.commit()
        (self.repo / path).unlink()
        head = self.commit()
        plan = ci.event_plan("push", {"before": base, "after": head}, self.repo)
        self.assertFalse(plan["evaluate"])
        self.assertTrue(ci.JELLYFIN.issubset(plan["checks"]))

    def test_cli_outputs_and_gate_use_the_same_selection(self):
        self.check_cli_selection("docs/new-guide.md", ["formatting"], "false")

    def test_cli_outputs_and_gate_use_the_same_selection_for_crowdsec(self):
        self.check_cli_selection(
            "tests/crowdsec_http.py",
            ["crowdsec-http", "crowdsec-observability", "formatting"],
            "true",
        )

    def check_cli_selection(self, path, checks, crowdsec):
        self.write(path, "fixture")
        head = self.commit()
        event_file = self.repo / "event.json"
        event_file.write_text(json.dumps({"before": self.initial, "after": head}))
        output_file = self.repo / "outputs"
        summary_file = self.repo / "summary"
        env = os.environ | {
            "GITHUB_EVENT_NAME": "push",
            "GITHUB_EVENT_PATH": str(event_file),
            "GITHUB_OUTPUT": str(output_file),
            "GITHUB_STEP_SUMMARY": str(summary_file),
        }
        subprocess.run(
            [
                sys.executable,
                "-B",
                str(ROOT / ".github/scripts/flake_ci.py"),
                "classify",
            ],
            cwd=self.repo,
            env=env,
            check=True,
            capture_output=True,
        )
        outputs = dict(
            line.split("=", 1) for line in output_file.read_text().splitlines()
        )
        self.assertEqual(set(outputs), {"plan", *CLASSIFIER_FLAGS})
        source = (ROOT / ".github/workflows/flake-check.yml").read_text()
        outputs = classifier_outputs(source, outputs)
        plan = json.loads(outputs["plan"])
        self.assertCountEqual(plan["checks"], checks)
        self.assertEqual(outputs["crowdsec"], crowdsec)
        for key in CLASSIFIER_FLAGS:
            self.assertEqual(outputs[key], str(plan[key]).lower())
        needs = {
            "classify": {"result": "success", "outputs": outputs},
            "evaluate": {"result": "skipped"},
            "deployment": {"result": "skipped"},
            "runtime": {"result": "skipped"},
            "grouped": {"result": "success"},
            "lifecycle": {"result": "skipped"},
        }
        # An affected-only plan may still retry its selected worker.
        env["GITHUB_RUN_ATTEMPT"] = "2"
        env["NEEDS"] = json.dumps(needs)
        command = [
            sys.executable,
            "-B",
            str(ROOT / ".github/scripts/flake_ci.py"),
            "gate",
        ]
        self.assertEqual(
            subprocess.run(
                command, env=env, capture_output=True, check=False
            ).returncode,
            0,
        )
        needs["grouped"]["result"] = "skipped"
        env["NEEDS"] = json.dumps(needs)
        self.assertNotEqual(
            subprocess.run(
                command, env=env, capture_output=True, check=False
            ).returncode,
            0,
        )

    def test_full_workflow_cannot_classify_a_mapped_push_as_partial(self):
        self.write("docs/new-guide.md", "documentation")
        head = self.commit()
        event_file = self.repo / "event.json"
        event_file.write_text(json.dumps({"before": self.initial, "after": head}))
        for expected_sha, expected_code in ((head, 0), (self.initial, 1)):
            with self.subTest(expected_sha=expected_sha):
                result = subprocess.run(
                    [
                        sys.executable,
                        "-B",
                        str(ROOT / ".github/scripts/flake_ci.py"),
                        "classify",
                        "--full",
                    ],
                    cwd=self.repo,
                    env=os.environ
                    | {
                        "GITHUB_EVENT_NAME": "push",
                        "GITHUB_EVENT_PATH": str(event_file),
                        "GITHUB_SHA": head,
                        "GITHUB_RUN_ATTEMPT": "2",
                        "EXPECTED_SHA": expected_sha,
                        "GITHUB_OUTPUT": "",
                        "GITHUB_STEP_SUMMARY": "",
                    },
                    text=True,
                    capture_output=True,
                )
                self.assertEqual(result.returncode, expected_code, result.stderr)
                if expected_code == 0:
                    plan = json.loads(result.stdout)
                    self.assertTrue(plan["full"])
                    self.assertEqual(plan["attempt"], "2")
                    self.assertTrue(plan["evaluate"])
                    self.assertTrue(plan["lifecycle"])
                else:
                    self.assertEqual(result.stdout, "")

    def test_unavailable_history_and_new_branch_fail_closed(self):
        for base in ("f" * 40, "0" * 40, "--help"):
            plan = ci.event_plan(
                "push", {"before": base, "after": self.initial}, self.repo
            )
            self.assertTrue(plan["full"])

    def test_dispatch_rejects_a_branch_that_moved_before_the_run_started(self):
        event_file = self.repo / "event.json"
        event_file.write_text("{}")
        output_file = self.repo / "outputs"
        result = subprocess.run(
            [
                sys.executable,
                "-B",
                str(ROOT / ".github/scripts/flake_ci.py"),
                "classify",
            ],
            cwd=self.repo,
            env=os.environ
            | {
                "GITHUB_EVENT_NAME": "workflow_dispatch",
                "GITHUB_EVENT_PATH": str(event_file),
                "EXPECTED_SHA": self.initial,
                "GITHUB_SHA": "f" * 40,
                "GITHUB_OUTPUT": str(output_file),
                "GITHUB_STEP_SUMMARY": "",
            },
            capture_output=True,
            text=True,
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("requested revision", result.stderr)
        self.assertEqual(result.stdout, "")
        self.assertFalse(output_file.exists())


class FixturePreparationTests(unittest.TestCase):
    def test_preparation_failure_propagates(self):
        with (
            patch.object(ci, "nix", side_effect=RuntimeError("fixture failed")),
            self.assertRaises(RuntimeError),
        ):
            ci.prepare_crowdsec()


if __name__ == "__main__":
    unittest.main()
