"""Run the actual host-related workflow shell blocks on synthetic public repos."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

import yaml

SOURCE = Path(os.environ.get("INVENTORY_SOURCE", Path(__file__).resolve().parents[1]))
SCRATCH = Path(tempfile.gettempdir())


def workflow(name):
    return yaml.load(
        (SOURCE / ".github/workflows" / (name + ".yml")).read_text(),
        Loader=yaml.BaseLoader,
    )


class WorkflowFixtures(unittest.TestCase):
    def fixture(self, root, hosts):
        relative = ".github/scripts/discover_hosts.py"
        destination = root / relative
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(SOURCE / relative, destination)
        registry = root / "lib/physical-hosts.json"
        registry.parent.mkdir(exist_ok=True)
        registry.write_text(json.dumps(hosts))
        (root / "modules/core").mkdir(parents=True)
        (root / "modules/core/locale.nix").write_text('{ time.timeZone = "UTC"; }')
        for host in ("snowfall", "build-node"):
            folder = root / "hosts" / host
            folder.mkdir(parents=True)
            (folder / (host + ".nix")).write_text(
                '{ networking.hostName = "'
                + host
                + '"; services.openssh.enable = true; }'
            )
            (folder / "hardware-configuration.nix").write_text("{}")
        return registry

    def env(self, root):
        return os.environ | {
            "GITHUB_OUTPUT": str(root / "github-output"),
            "GIT_CONFIG_GLOBAL": "/dev/null",
            "GIT_CONFIG_NOSYSTEM": "1",
            "PYTHONDONTWRITEBYTECODE": "1",
        }

    def run_block(self, root, script, *, success=True, env=None):
        script = script.replace("${{ github.base_ref }}", "main").replace(
            "${{ github.event.number }}", "42"
        )
        self.assertNotIn("${{", script)
        result = subprocess.run(
            ["bash", "-e", "-o", "pipefail", "-c", script],
            cwd=root,
            env=env or self.env(root),
            capture_output=True,
            text=True,
            check=False,
        )
        if success:
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        else:
            self.assertNotEqual(result.returncode, 0)
        return result

    def test_deployment_schema_triggers_configuration_validation(self):
        triggers = workflow("validate-config")["on"]
        for event in ("pull_request", "push"):
            with self.subTest(event=event):
                self.assertIn(
                    "lib/deployment-record.schema.json", triggers[event]["paths"]
                )

    def test_discovery_jobs_with_sparse_checkout_and_empty_inventory(self):
        for name in ("validate-config", "health-check"):
            job = workflow(name)["jobs"]["discover-hosts"]
            checkout = next(step for step in job["steps"] if "uses" in step)
            block = next(step["run"] for step in job["steps"] if "run" in step)
            for hosts in (["build-node", "snowfall"], []):
                with (
                    self.subTest(workflow=name, hosts=hosts),
                    tempfile.TemporaryDirectory(dir=SCRATCH) as scratch,
                ):
                    root = Path(scratch)
                    for rel in checkout["with"]["sparse-checkout"].splitlines():
                        target = root / rel.strip()
                        target.parent.mkdir(parents=True, exist_ok=True)
                        shutil.copyfile(SOURCE / rel.strip(), target)
                    (root / "lib/physical-hosts.json").write_text(json.dumps(hosts))
                    output = root / "github-output"
                    output.touch()
                    env = self.env(root)
                    bindir = root / "bin"
                    bindir.mkdir()
                    (bindir / "python3").symlink_to(shutil.which("python3"))
                    env["PATH"] = str(bindir)
                    bash = shutil.which("bash")
                    rendered = subprocess.run(
                        [bash, "-e", "-o", "pipefail", "-c", block],
                        cwd=root,
                        env=env,
                        capture_output=True,
                        text=True,
                        check=False,
                    )
                    if hosts:
                        self.assertEqual(rendered.returncode, 0, rendered.stderr)
                        self.assertEqual(
                            json.loads(
                                output.read_text().removeprefix("matrix=").strip()
                            ),
                            hosts,
                        )
                    else:
                        self.assertNotEqual(rendered.returncode, 0)
                        self.assertEqual(output.read_text(), "")

    def test_completeness_checks_every_inventory_host(self):
        job = workflow("compliance-check")["jobs"]["compliance-check"]
        block = next(
            step["run"]
            for step in job["steps"]
            if step.get("name") == "Check configuration completeness"
        )
        with tempfile.TemporaryDirectory(dir=SCRATCH) as scratch:
            root = Path(scratch)
            self.fixture(root, ["build-node", "snowfall"])
            self.run_block(root, block)
            report = (root / "compliance-report.md").read_text()
            self.assertIn("Host: build-node", report)
            self.assertIn("Host: snowfall", report)
            self.assertNotIn("Missing:", report)

    def impact_report(self, root, changes):
        steps = workflow("change-impact-analysis")["jobs"]["impact-analysis"]["steps"]
        self.fixture(root, ["snowfall"])
        (root / "flake.nix").write_text("{}")
        (root / "lib/host-configurations.nix").write_text("{}")
        (root / "flake.lock").write_text(
            json.dumps({"nodes": {"nixpkgs": {"locked": {"rev": "before"}}}}, indent=2)
        )
        env = self.env(root)

        def git(*args):
            return subprocess.check_output(
                [
                    "git",
                    "-c",
                    "user.name=Fixture",
                    "-c",
                    "user.email=fixture@example.invalid",
                    "-c",
                    "commit.gpgsign=false",
                    *args,
                ],
                cwd=root,
                env=env,
                stderr=subprocess.STDOUT,
            )

        git("init", "-q", "-b", "main")
        git("add", ".")
        git("commit", "-qm", "base")
        git("update-ref", "refs/remotes/origin/main", "HEAD")
        for path, content in changes.items():
            (root / path).write_text(content)
        git("add", "--", *changes)
        git("commit", "-qm", "change shared configuration")
        selected = {
            "Analyze changed files",
            "Analyze host impacts",
            "Analyze service impacts",
            "Analyze dependency impacts",
            "Generate deployment recommendations",
        }
        for step in steps:
            if step.get("name") in selected:
                result = self.run_block(root, step["run"])
                self.assertEqual(result.stderr, "")
        return (root / "impact-report.md").read_text()

    def test_registry_only_change_recommends_every_host(self):
        with tempfile.TemporaryDirectory(dir=SCRATCH) as scratch:
            report = self.impact_report(
                Path(scratch),
                {"lib/physical-hosts.json": '["build-node", "snowfall"]'},
            )
            self.assertIn(
                "nixosConfigurations.build-node.config.system.build.toplevel", report
            )
            self.assertIn(
                "nixosConfigurations.snowfall.config.system.build.toplevel", report
            )
            self.assertNotIn("Lock file updated", report)

    def test_shared_only_changes_do_not_claim_lock_updates(self):
        for path in ("flake.nix", "lib/host-configurations.nix"):
            with (
                self.subTest(path=path),
                tempfile.TemporaryDirectory(dir=SCRATCH) as scratch,
            ):
                report = self.impact_report(Path(scratch), {path: "{ # changed\n}"})
                self.assertIn("Shared flake/inventory changes detected", report)
                self.assertNotIn("Lock file updated", report)

    def test_lock_changes_report_updates_with_valid_dependency_counts(self):
        before = {"locked": {"rev": "before"}}
        after = {"locked": {"rev": "after"}}
        for nodes, counts in (
            ({"nixpkgs": after}, None),
            ({"nixpkgs": before, "new": after}, (1, 0)),
            ({}, (0, 1)),
        ):
            with (
                self.subTest(nodes=nodes),
                tempfile.TemporaryDirectory(dir=SCRATCH) as scratch,
            ):
                report = self.impact_report(
                    Path(scratch),
                    {"flake.lock": json.dumps({"nodes": nodes}, indent=2)},
                )
                self.assertIn("Lock file updated", report)
                if counts is None:
                    self.assertNotIn("Dependencies added:", report)
                    self.assertNotIn("Dependencies removed:", report)
                else:
                    self.assertIn(f"Dependencies added: {counts[0]}", report)
                    self.assertIn(f"Dependencies removed: {counts[1]}", report)


if __name__ == "__main__":
    unittest.main()
