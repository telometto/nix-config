"""Model event admission using the actual workflow expressions and classifier."""

import ast
import itertools
import re
import unittest
from pathlib import Path
from unittest.mock import patch

from test_flake_ci import ci

WORKFLOW = Path(__file__).resolve().parents[1] / "workflows/flake-check.yml"


def expression_value(expression, context):
    """Evaluate the Boolean/context subset used by the concurrency expressions."""
    source = expression.replace("&&", " and ").replace("||", " or ")
    source = re.sub(r"!(?!=)", "not ", source).strip()

    def value(node):
        if isinstance(node, ast.Constant):
            return node.value
        if isinstance(node, ast.Name):
            return context[node.id]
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
    ):
        event = {}
        if event_name == "pull_request":
            event = {
                "action": action,
                "pull_request": {
                    "auto_merge": auto_merge,
                    "head": {"repo": {"full_name": source_repo}},
                },
            }
        context = {
            "github": {
                "event_name": event_name,
                "event": event,
                "repository": "owner/config",
                "head_ref": branch if event_name == "pull_request" else "",
                "ref_name": "42/merge" if event_name == "pull_request" else branch,
            }
        }
        group = re.sub(
            r"\$\{\{ (.*?) \}\}",
            lambda match: str(expression_value(match[1], context)),
            self.group,
        )
        with patch.object(
            ci, "changed_paths", return_value=["hosts/snowfall/packages.nix"]
        ):
            plan = ci.event_plan(event_name, event)
        return group, expression_value(self.cancel, context), plan

    def test_delayed_formatter_push_cannot_cancel_full_validation_in_either_order(self):
        # The PAT push captures auto_merge: null before the formatter requests
        # full validation and arms auto-merge with GITHUB_TOKEN.
        affected = self.run_context("pull_request", auto_merge=None)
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
                    for group, cancel, plan in order:
                        if cancel or group not in active:
                            active[group] = plan
                    self.assertTrue(any(plan["full"] for plan in active.values()))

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

    def test_branches_forks_and_nightly_runs_remain_independent(self):
        affected = self.run_context("pull_request")[0]
        full = self.run_context("workflow_dispatch")[0]
        self.assertNotEqual(
            affected, self.run_context("pull_request", source_repo="fork/config")[0]
        )
        self.assertNotEqual(
            full, self.run_context("workflow_dispatch", branch="another-branch")[0]
        )
        nightly = self.run_context("schedule")
        self.assertNotIn(nightly[0], (affected, full))
        self.assertFalse(nightly[1])
