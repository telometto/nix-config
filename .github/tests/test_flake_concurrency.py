"""Model event admission using the actual workflow expressions and classifier."""

import ast
import itertools
import re
import unittest
from pathlib import Path
from unittest.mock import patch

from test_flake_ci import ci

WORKFLOW = Path(__file__).resolve().parents[1] / "workflows/flake-check.yml"
AFFECTED_WORKFLOW = WORKFLOW.with_name("affected-checks.yml")


def expression_value(expression, context):
    """Evaluate the Boolean/context subset used by the concurrency expressions."""
    source = expression.replace("&&", " and ").replace("||", " or ")
    source = re.sub(r"!(?!=)", "not ", source).strip()

    def value(node):
        if isinstance(node, ast.Constant):
            return node.value
        if isinstance(node, ast.Name):
            return context[node.id]
        if (
            isinstance(node, ast.Call)
            and isinstance(node.func, ast.Name)
            and node.func.id == "always"
            and not node.args
        ):
            return True
        if isinstance(node, ast.Attribute):
            return (value(node.value) or {}).get(node.attr)
        if isinstance(node, ast.UnaryOp) and isinstance(node.op, ast.Not):
            return not value(node.operand)
        if isinstance(node, ast.BoolOp):
            for operand in node.values:
                result = value(operand)
                if isinstance(node.op, ast.And) and not result:
                    return result
                if isinstance(node.op, ast.Or) and result:
                    return result
            return result
        if isinstance(node, ast.Compare) and len(node.ops) == 1:
            equal = value(node.left) == value(node.comparators[0])
            if isinstance(node.ops[0], ast.Eq):
                return equal
            if isinstance(node.ops[0], ast.NotEq):
                return not equal
        raise AssertionError(f"Unsupported workflow expression: {ast.dump(node)}")

    return value(ast.parse(source, mode="eval").body)


class FlakeConcurrencyTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        block = WORKFLOW.read_text().split("\nconcurrency:\n", 1)[1]
        block = block.split("\npermissions:\n", 1)[0]
        cls.group = re.search(r"^    group: (.+)$", block, re.MULTILINE)[1]
        cls.cancel = re.search(
            r"^    cancel-in-progress: \$\{\{ (.+) \}\}$", block, re.MULTILINE
        )[1]

    def run_context(
        self,
        event_name,
        *,
        action="synchronize",
        auto_merge=None,
        branch="codex/snowfall",
        source_repo="owner/config",
        affected=False,
        revision="a" * 40,
        expected_sha="",
        github_sha=None,
    ):
        event = {}
        if event_name == "pull_request":
            event = {
                "action": action,
                "pull_request": {
                    "auto_merge": auto_merge,
                    "head": {"sha": revision, "repo": {"full_name": source_repo}},
                },
            }
        context = {
            "inputs": {"affected": affected, "expected_sha": expected_sha},
            "github": {
                "event_name": event_name,
                "event": event,
                "repository": "owner/config",
                "sha": github_sha or revision,
                "head_ref": branch if event_name == "pull_request" else "",
                "ref_name": "42/merge" if event_name == "pull_request" else branch,
            },
        }
        group = re.sub(
            r"\$\{\{ (.*?) \}\}",
            lambda match: str(expression_value(match[1], context)),
            self.group,
        )
        with patch.object(
            ci, "changed_paths", return_value=["hosts/snowfall/packages.nix"]
        ):
            command = re.search(
                r"run: (python3 -B .github/scripts/flake_ci.py classify.*)",
                WORKFLOW.read_text(),
            )[1]
            command = re.sub(
                r"\$\{\{ (.*?) \}\}",
                lambda match: str(expression_value(match[1], context)),
                command,
            )
            plan = (
                ci.make_plan(full=True)
                if "--full" in command.split()
                else ci.event_plan(event_name, event)
            )
        return group, expression_value(self.cancel, context), plan

    def test_delayed_formatter_push_cannot_cancel_full_validation_in_either_order(self):
        # The PAT push captures auto_merge: null before the formatter requests
        # full validation and arms auto-merge with GITHUB_TOKEN.
        affected = self.run_context("pull_request", auto_merge=None, affected=True)
        self.assertFalse(affected[2]["full"])
        for event_name, kwargs in (
            ("workflow_dispatch", {}),
            ("pull_request", {"action": "ready_for_review"}),
            ("pull_request", {"action": "auto_merge_enabled"}),
            ("pull_request", {"auto_merge": {"enabled_by": {}}}),
        ):
            full = self.run_context(event_name, **kwargs)
            self.assertTrue(full[2]["full"])
            # Distinct groups protect pending requests as well as active runs.
            with self.subTest(event_name=event_name, kwargs=kwargs):
                self.assertNotEqual(affected[0], full[0])
                for order in itertools.permutations((affected, full)):
                    active = {}
                    latest_suites = {}
                    for group, cancel, plan in order:
                        if cancel or group not in active:
                            active[group] = plan
                        workflow = (
                            AFFECTED_WORKFLOW if group == affected[0] else WORKFLOW
                        )
                        context = {
                            "inputs": {"affected": workflow == AFFECTED_WORKFLOW}
                        }
                        coverage = re.search(
                            r"    coverage-result:\n        name: \$\{\{ (.+) \}\}",
                            WORKFLOW.read_text(),
                        )[1]
                        latest_suites[workflow.name] = {
                            expression_value(coverage, context)
                        }
                    self.assertTrue(any(plan["full"] for plan in active.values()))
                    self.assertIn("full-suite", latest_suites[WORKFLOW.name])

    def test_explicit_full_requests_share_the_branch_group(self):
        full = self.run_context("workflow_dispatch")
        for kwargs in (
            {"action": "ready_for_review"},
            {"action": "auto_merge_enabled"},
            {"auto_merge": {"enabled_by": {}}},
        ):
            with self.subTest(kwargs=kwargs):
                self.assertEqual(self.run_context("pull_request", **kwargs)[0], full[0])
        self.assertTrue(full[1])
        self.assertTrue(self.run_context("pull_request")[1])

    def test_stale_dispatch_cannot_cancel_current_revision_validation(self):
        current = "b" * 40
        valid = self.run_context(
            "workflow_dispatch", revision=current, expected_sha=current
        )
        stale = self.run_context(
            "workflow_dispatch", revision=current, expected_sha="a" * 40
        )
        self.assertNotEqual(stale[0], valid[0])
        native = self.run_context(
            "pull_request",
            action="ready_for_review",
            revision=current,
            github_sha="c" * 40,
        )
        self.assertEqual(native[0], valid[0])
        self.assertEqual(
            self.run_context("pull_request", affected=True, revision=current)[0],
            self.run_context("pull_request", affected=True, revision="a" * 40)[0],
        )

    def test_branches_forks_and_nightly_runs_remain_independent(self):
        affected = self.run_context("pull_request", affected=True)[0]
        full = self.run_context("workflow_dispatch")[0]
        self.assertNotEqual(
            affected,
            self.run_context("pull_request", source_repo="fork/config", affected=True)[
                0
            ],
        )
        self.assertNotEqual(
            full, self.run_context("workflow_dispatch", branch="another-branch")[0]
        )
        nightly = self.run_context("schedule")
        self.assertNotIn(nightly[0], (affected, full))
        self.assertFalse(nightly[1])

    def test_later_affected_events_leave_the_required_full_result_eligible(self):
        source = WORKFLOW.read_text()
        actions = re.search(r"pull_request:\n        types: \[([^]]+)\]", source)[
            1
        ].split(", ")
        coverage = re.search(
            r"    coverage-result:\n        name: \$\{\{ (.+) \}\}", source
        )[1]
        latest_suites = {}
        for action in ("ready_for_review", "reopened", "synchronize"):
            if action in actions:
                event = {"action": action, "pull_request": {"auto_merge": None}}
                with patch.object(
                    ci, "changed_paths", return_value=["hosts/snowfall/packages.nix"]
                ):
                    plan = ci.event_plan("pull_request", event)
                context = {
                    "inputs": {"affected": False},
                    "needs": {
                        "classify": {"outputs": {"full": str(plan["full"]).lower()}}
                    },
                }
                latest_suites[WORKFLOW.name] = {expression_value(coverage, context)}
            with self.subTest(action=action):
                self.assertIn("full-suite", latest_suites[WORKFLOW.name])

    def test_affected_workflow_reuses_workers_without_required_check_names(self):
        source = AFFECTED_WORKFLOW.read_text()
        self.assertIn(
            "uses: ./.github/workflows/flake-check.yml\n        with:\n            affected: true",
            source,
        )
        self.assertIn("types: [opened, synchronize, reopened]", source)
        self.assertNotRegex(source, r"(?m)^\s+name: (?:flake-check|full-suite)$")
        names = re.findall(
            r"^        name: \$\{\{ (.+) \}\}$", WORKFLOW.read_text(), re.MULTILINE
        )
        for affected in (False, True):
            with self.subTest(affected=affected):
                context = {"inputs": {"affected": affected}}
                gates = {expression_value(name, context) for name in names}
                self.assertEqual(
                    bool(gates & {"flake-check", "full-suite"}), not affected
                )
                if not affected:
                    self.assertEqual(gates, {"flake-check", "full-suite"})

    def test_shared_and_auto_merging_changes_route_to_full_validation(self):
        source = AFFECTED_WORKFLOW.read_text()
        request_condition = re.search(
            r"    request-full:\n        needs: select\n        if: (.+)", source
        )[1]
        affected_condition = re.search(
            r"    affected:\n        needs: select\n        if: (.+)", source
        )[1]
        self.assertIn(
            'run: bash .github/scripts/request-full-suite.sh "$PR_NUMBER"', source
        )
        self.assertIn("EXPECTED_SHA: ${{ github.event.pull_request.head.sha }}", source)
        for path, auto_merge, expected_full in (
            ("README.md", None, False),
            ("hosts/snowfall/packages.nix", None, False),
            ("flake.lock", None, True),
            (".github/workflows/affected-checks.yml", None, True),
            ("hosts/snowfall/packages.nix", {"enabled_by": {}}, True),
        ):
            for source_repo in ("owner/config", "fork/config"):
                event = {
                    "action": "synchronize",
                    "pull_request": {
                        "auto_merge": auto_merge,
                        "head": {"repo": {"full_name": source_repo}},
                    },
                }
                with self.subTest(
                    path=path, auto_merge=auto_merge, source_repo=source_repo
                ):
                    with patch.object(ci, "changed_paths", return_value=[path]):
                        plan = ci.event_plan("pull_request", event)
                    context = {
                        "github": {"event": event, "repository": "owner/config"},
                        "needs": {
                            "select": {"outputs": {"full": str(plan["full"]).lower()}}
                        },
                    }
                    self.assertEqual(
                        expression_value(affected_condition, context), not expected_full
                    )
                    self.assertEqual(
                        expression_value(request_condition, context),
                        expected_full and source_repo == "owner/config",
                    )
