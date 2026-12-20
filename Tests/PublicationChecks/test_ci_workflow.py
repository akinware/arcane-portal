from __future__ import annotations

import fnmatch
import http.server
import json
import os
import subprocess
import sys
import tempfile
import threading
import unittest
from pathlib import Path
from typing import Any

REPO_ROOT = Path(__file__).resolve().parents[2]
CI_WORKFLOW = REPO_ROOT / ".github/workflows/ci.yml"
DEDUPE_SCRIPT = REPO_ROOT / "scripts/check_ci_push_dedupe.py"

sys.path.insert(0, str(REPO_ROOT / "scripts"))
import check_ci_push_dedupe as dedupe  # noqa: E402


def load_ci_workflow() -> dict[str, Any]:
    result = subprocess.run(
        [
            "ruby",
            "-ryaml",
            "-rjson",
            "-e",
            "puts JSON.generate(YAML.load_file(ARGV[0]))",
            str(CI_WORKFLOW),
        ],
        capture_output=True,
        text=True,
        check=True,
    )
    data = json.loads(result.stdout)
    if "on" not in data and "true" in data:
        data["on"] = data.pop("true")
    return data


def workflow_triggers_on_event(workflow: dict[str, Any], event_name: str, ref: str) -> bool:
    on_block = workflow["on"]
    if event_name not in on_block:
        return False
    if event_name != "push":
        return True

    push_cfg = on_block["push"] or {}
    if ref.startswith("refs/tags/"):
        tag_name = ref[len("refs/tags/") :]
        tags_ignore = push_cfg.get("tags-ignore") or []
        if any(fnmatch.fnmatch(tag_name, pattern) for pattern in tags_ignore):
            return False
        tags = push_cfg.get("tags")
        if tags is not None:
            return any(fnmatch.fnmatch(tag_name, pattern) for pattern in tags)
        return "branches" not in push_cfg

    if ref.startswith("refs/heads/"):
        branch_name = ref[len("refs/heads/") :]
        branches = push_cfg.get("branches")
        if branches is not None:
            return any(fnmatch.fnmatch(branch_name, pattern) for pattern in branches)
        return True
    return False


def evaluate_concurrency(
    workflow: dict[str, Any],
    *,
    event_name: str,
    ref: str,
    ref_protected: bool,
    run_id: str,
) -> tuple[str, bool]:
    concurrency = workflow["concurrency"]
    group_expr = concurrency["group"]
    cancel_expr = concurrency["cancel-in-progress"]
    assert "github.ref_protected" in group_expr
    assert "github.run_id" in group_expr
    assert "github.ref_protected" in cancel_expr

    workflow_name = workflow["name"]
    is_protected_push = event_name == "push" and (ref == "refs/heads/main" or ref_protected)
    if is_protected_push:
        return f"checks-{workflow_name}-{ref}-{run_id}", False
    return f"checks-{workflow_name}-{event_name}-{ref}", True


def evaluate_job_routing(
    workflow: dict[str, Any],
    *,
    event_name: str,
    ref: str,
    ref_protected: bool,
    route_result: str = "success",
    route_run_tests: str = "true",
    workflow_cancelled: bool = False,
) -> tuple[bool, bool]:
    route_job = workflow["jobs"]["route"]
    test_job = workflow["jobs"]["test"]
    assert "github.ref_protected" in route_job["if"]
    assert "needs.route.outputs.run_tests != 'false'" in test_job["if"]

    route_runs = event_name == "push" and ref != "refs/heads/main" and not ref_protected
    effective_route_result = route_result if route_runs else "skipped"
    effective_output = route_run_tests if route_runs and effective_route_result == "success" else ""

    test_runs = (
        not workflow_cancelled
        and effective_route_result != "cancelled"
        and (
            event_name != "push"
            or effective_route_result != "success"
            or effective_output != "false"
        )
    )
    return route_runs, test_runs


def simulate_concurrency_queue(
    runs: list[tuple[str, str, bool]],
) -> dict[str, str]:
    """Simulate GitHub Actions concurrency: max 1 running + 1 pending per group.

    Each item is (run_label, group, cancel_in_progress). Returns final state
    ('running', 'pending', or 'cancelled') for each run_label.
    """
    state: dict[str, str] = {}
    running_by_group: dict[str, str] = {}
    pending_by_group: dict[str, str] = {}

    for label, group, cancel_in_progress in runs:
        if cancel_in_progress:
            if group in running_by_group:
                state[running_by_group.pop(group)] = "cancelled"
            if group in pending_by_group:
                state[pending_by_group.pop(group)] = "cancelled"
            running_by_group[group] = label
            state[label] = "running"
        else:
            if group not in running_by_group:
                running_by_group[group] = label
                state[label] = "running"
            else:
                if group in pending_by_group:
                    state[pending_by_group[group]] = "cancelled"
                pending_by_group[group] = label
                state[label] = "pending"
    return state


class CIWorkflowModelTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.workflow = load_ci_workflow()

    def test_triggers_preserve_branches_exclude_tags_and_keep_prs_and_dispatch(self) -> None:
        self.assertTrue(workflow_triggers_on_event(self.workflow, "push", "refs/heads/main"))
        self.assertTrue(
            workflow_triggers_on_event(self.workflow, "push", "refs/heads/feature/pre-pr-branch")
        )
        self.assertFalse(workflow_triggers_on_event(self.workflow, "push", "refs/tags/v0.3.0"))
        self.assertTrue(
            workflow_triggers_on_event(self.workflow, "pull_request", "refs/pull/56/merge")
        )
        self.assertTrue(
            workflow_triggers_on_event(self.workflow, "workflow_dispatch", "refs/heads/main")
        )

    def test_permissions_and_test_job_contract(self) -> None:
        self.assertEqual(self.workflow["permissions"], {"contents": "read"})
        route_job = self.workflow["jobs"]["route"]
        test_job = self.workflow["jobs"]["test"]

        self.assertEqual(
            route_job["permissions"],
            {"contents": "read", "pull-requests": "read", "actions": "read"},
        )
        self.assertNotIn("permissions", test_job)
        self.assertEqual(test_job["runs-on"], "macos-26")
        self.assertEqual(test_job["needs"], "route")

        primary_checkout = test_job["steps"][0]
        self.assertTrue(primary_checkout["uses"].startswith("actions/checkout@"))
        self.assertEqual(primary_checkout["with"].get("persist-credentials"), False)
        self.assertNotIn("ref", primary_checkout["with"])

    def test_main_and_protected_pushes_use_distinct_groups_and_never_replace_pending_b(self) -> None:
        for ref, protected in [
            ("refs/heads/main", False),
            ("refs/heads/release/0.3", True),
        ]:
            group_a, cancel_a = evaluate_concurrency(
                self.workflow, event_name="push", ref=ref, ref_protected=protected, run_id="101"
            )
            group_b, cancel_b = evaluate_concurrency(
                self.workflow, event_name="push", ref=ref, ref_protected=protected, run_id="102"
            )
            group_c, cancel_c = evaluate_concurrency(
                self.workflow, event_name="push", ref=ref, ref_protected=protected, run_id="103"
            )
            self.assertEqual(len({group_a, group_b, group_c}), 3)
            self.assertFalse(cancel_a)
            self.assertFalse(cancel_b)
            self.assertFalse(cancel_c)

            states = simulate_concurrency_queue(
                [("A", group_a, cancel_a), ("B", group_b, cancel_b), ("C", group_c, cancel_c)]
            )
            self.assertEqual(states, {"A": "running", "B": "running", "C": "running"})

            route_runs, test_runs = evaluate_job_routing(
                self.workflow, event_name="push", ref=ref, ref_protected=protected
            )
            self.assertFalse(route_runs)
            self.assertTrue(test_runs)

    def test_pr_revisions_and_fork_prs_run_independently_and_cancel_superseded_runs(self) -> None:
        group_1, cancel_1 = evaluate_concurrency(
            self.workflow,
            event_name="pull_request",
            ref="refs/pull/56/merge",
            ref_protected=False,
            run_id="201",
        )
        group_2, cancel_2 = evaluate_concurrency(
            self.workflow,
            event_name="pull_request",
            ref="refs/pull/56/merge",
            ref_protected=False,
            run_id="202",
        )
        self.assertEqual(group_1, group_2)
        self.assertTrue(cancel_1)
        self.assertTrue(cancel_2)

        states = simulate_concurrency_queue([("rev1", group_1, cancel_1), ("rev2", group_2, cancel_2)])
        self.assertEqual(states, {"rev1": "cancelled", "rev2": "running"})

        route_runs, test_runs = evaluate_job_routing(
            self.workflow,
            event_name="pull_request",
            ref="refs/pull/56/merge",
            ref_protected=False,
            route_run_tests="false",
        )
        self.assertFalse(route_runs)
        self.assertTrue(test_runs)

    def test_same_repo_sync_and_standalone_branch_routing(self) -> None:
        # Standalone / pre-PR branch push: route runs and requests full tests.
        route_runs, test_runs = evaluate_job_routing(
            self.workflow,
            event_name="push",
            ref="refs/heads/feature-x",
            ref_protected=False,
            route_result="success",
            route_run_tests="true",
        )
        self.assertTrue(route_runs)
        self.assertTrue(test_runs)

        # Same-repo sync with positive PR pairing: push skips duplicate macOS test job,
        # while the independent pull_request run still executes test.
        push_route, push_test = evaluate_job_routing(
            self.workflow,
            event_name="push",
            ref="refs/heads/feature-x",
            ref_protected=False,
            route_result="success",
            route_run_tests="false",
        )
        pr_route, pr_test = evaluate_job_routing(
            self.workflow,
            event_name="pull_request",
            ref="refs/pull/56/merge",
            ref_protected=False,
        )
        self.assertTrue(push_route)
        self.assertFalse(push_test)
        self.assertFalse(pr_route)
        self.assertTrue(pr_test)

        # Route lookup crash fails open to running full test job.
        _, test_after_route_failure = evaluate_job_routing(
            self.workflow,
            event_name="push",
            ref="refs/heads/feature-x",
            ref_protected=False,
            route_result="failure",
            route_run_tests="false",
        )
        self.assertTrue(test_after_route_failure)

        # Cancelled route or cancelled workflow does not start test job.
        _, test_after_route_cancel = evaluate_job_routing(
            self.workflow,
            event_name="push",
            ref="refs/heads/feature-x",
            ref_protected=False,
            route_result="cancelled",
            route_run_tests="true",
        )
        self.assertFalse(test_after_route_cancel)

        _, test_after_workflow_cancel = evaluate_job_routing(
            self.workflow,
            event_name="push",
            ref="refs/heads/feature-x",
            ref_protected=False,
            route_result="success",
            route_run_tests="true",
            workflow_cancelled=True,
        )
        self.assertFalse(test_after_workflow_cancel)

    def test_workflow_dispatch_does_not_collide_with_main_push_group(self) -> None:
        push_group, _ = evaluate_concurrency(
            self.workflow,
            event_name="push",
            ref="refs/heads/main",
            ref_protected=False,
            run_id="301",
        )
        dispatch_group, dispatch_cancel = evaluate_concurrency(
            self.workflow,
            event_name="workflow_dispatch",
            ref="refs/heads/main",
            ref_protected=False,
            run_id="302",
        )
        self.assertNotEqual(push_group, dispatch_group)
        self.assertTrue(dispatch_cancel)
        route_runs, test_runs = evaluate_job_routing(
            self.workflow,
            event_name="workflow_dispatch",
            ref="refs/heads/main",
            ref_protected=False,
        )
        self.assertFalse(route_runs)
        self.assertTrue(test_runs)


class PushDedupeScriptTests(unittest.TestCase):
    REPO = "akinware/arcane-portal"
    BRANCH = "feature-sync"
    REF = "refs/heads/feature-sync"
    SHA = "4ea1854aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    BASE_REF = "main"
    BASE_SHA = "7f3f1e3dfa01939c8ef3eef9fbef26444f4487bc"
    OLDER_BASE_SHA = "0000000000000000000000000000000000000001"

    def _make_pr(
        self,
        *,
        number: int = 56,
        sha: str | None = None,
        branch: str | None = None,
        repo: str | None = None,
        base_ref: str | None = None,
        base_sha: str | None = None,
        include_base: bool = True,
        mergeable: bool | None = True,
        mergeable_state: str | None = "clean",
    ) -> dict[str, Any]:
        pr: dict[str, Any] = {
            "number": number,
            "state": "open",
            "mergeable": mergeable,
            "mergeable_state": mergeable_state,
            "head": {
                "ref": branch if branch is not None else self.BRANCH,
                "sha": sha if sha is not None else self.SHA,
                "repo": {"full_name": repo if repo is not None else self.REPO},
            },
        }
        if include_base:
            pr["base"] = {
                "ref": base_ref if base_ref is not None else self.BASE_REF,
                "sha": base_sha if base_sha is not None else self.BASE_SHA,
            }
        return pr

    def _make_run(
        self,
        *,
        run_id: int = 999,
        event: str = "pull_request",
        sha: str | None = None,
        branch: str | None = None,
        repo: str | None = None,
        base_ref: str | None = None,
        base_sha: str | None = None,
        status: str = "queued",
        conclusion: str | None = None,
        pr_numbers: list[int] | None = None,
        include_pull_requests: bool = True,
        include_pr_base: bool = True,
    ) -> dict[str, Any]:
        head_sha = sha if sha is not None else self.SHA
        head_branch = branch if branch is not None else self.BRANCH
        target_ref = base_ref if base_ref is not None else self.BASE_REF
        target_sha = base_sha if base_sha is not None else self.BASE_SHA
        run: dict[str, Any] = {
            "id": run_id,
            "event": event,
            "head_sha": head_sha,
            "head_branch": head_branch,
            "head_repository": {"full_name": repo if repo is not None else self.REPO},
            "status": status,
            "conclusion": conclusion,
        }
        if include_pull_requests:
            entries: list[dict[str, Any]] = []
            for number in pr_numbers if pr_numbers is not None else [56]:
                entry: dict[str, Any] = {
                    "number": number,
                    "head": {"ref": head_branch, "sha": head_sha},
                }
                if include_pr_base:
                    entry["base"] = {"ref": target_ref, "sha": target_sha}
                entries.append(entry)
            run["pull_requests"] = entries
        return run

    def test_main_and_protected_refs_always_run_without_api_calls(self) -> None:
        calls: list[str] = []

        def fail_if_called(url: str) -> Any:
            calls.append(url)
            raise AssertionError("API should not be called for main/protected refs")

        for ref, protected in [("refs/heads/main", False), ("refs/heads/release", True)]:
            decision = dedupe.should_run_push_tests(
                event_name="push",
                repository=self.REPO,
                ref=ref,
                ref_name=ref.removeprefix("refs/heads/"),
                ref_protected=protected,
                head_sha=self.SHA,
                fetch_json=fail_if_called,
            )
            self.assertTrue(decision.run_tests)
        self.assertEqual(calls, [])

    def test_standalone_pre_pr_push_runs_immediately_without_retries(self) -> None:
        sleeps: list[float] = []
        decision = dedupe.should_run_push_tests(
            event_name="push",
            repository=self.REPO,
            ref=self.REF,
            ref_name=self.BRANCH,
            ref_protected=False,
            head_sha=self.SHA,
            fetch_json=lambda _url: [],
            retry_delays=(3.0, 5.0),
            sleep_fn=sleeps.append,
        )
        self.assertTrue(decision.run_tests)
        self.assertEqual(sleeps, [])

    def test_same_repo_sync_with_active_or_completed_pr_run_skips_duplicate_push(self) -> None:
        for status, conclusion in [("queued", None), ("in_progress", None), ("completed", "success")]:
            pr = self._make_pr(mergeable=True, mergeable_state="clean")
            run = self._make_run(status=status, conclusion=conclusion)

            def fetch(url: str, _pr: dict[str, Any] = pr, _run: dict[str, Any] = run) -> Any:
                if "/pulls?" in url:
                    return [_pr]
                if "/pulls/56" in url:
                    return _pr
                if "/actions/workflows/ci.yml/runs?" in url:
                    return {"workflow_runs": [_run]}
                raise AssertionError(f"Unexpected URL: {url}")

            decision = dedupe.should_run_push_tests(
                event_name="push",
                repository=self.REPO,
                ref=self.REF,
                ref_name=self.BRANCH,
                ref_protected=False,
                head_sha=self.SHA,
                current_run_id="500",
                fetch_json=fetch,
                retry_delays=(0.0,),
                sleep_fn=lambda _: None,
            )
            self.assertFalse(decision.run_tests, f"Expected skip for {status}/{conclusion}")

    def test_conflicted_pr_runs_full_push_check_immediately(self) -> None:
        for mergeable, state in [(False, "dirty"), (True, "dirty"), (False, "clean")]:
            sleeps: list[float] = []
            pr = self._make_pr(mergeable=mergeable, mergeable_state=state)

            def fetch(url: str, _pr: dict[str, Any] = pr) -> Any:
                if "/pulls?" in url:
                    return [_pr]
                if "/pulls/56" in url:
                    return _pr
                raise AssertionError(f"Should not query workflow runs for conflicted PR: {url}")

            decision = dedupe.should_run_push_tests(
                event_name="push",
                repository=self.REPO,
                ref=self.REF,
                ref_name=self.BRANCH,
                ref_protected=False,
                head_sha=self.SHA,
                fetch_json=fetch,
                retry_delays=(3.0, 5.0),
                sleep_fn=sleeps.append,
            )
            self.assertTrue(decision.run_tests)
            self.assertEqual(sleeps, [])

    def test_uncertain_mergeability_runs_full_push_check_after_retries(self) -> None:
        sleeps: list[float] = []
        pr = self._make_pr(mergeable=None, mergeable_state="unknown")

        def fetch(url: str) -> Any:
            if "/pulls?" in url:
                return [pr]
            if "/pulls/56" in url:
                return pr
            raise AssertionError(f"Unexpected URL: {url}")

        decision = dedupe.should_run_push_tests(
            event_name="push",
            repository=self.REPO,
            ref=self.REF,
            ref_name=self.BRANCH,
            ref_protected=False,
            head_sha=self.SHA,
            fetch_json=fetch,
            retry_delays=(1.0, 2.0),
            sleep_fn=sleeps.append,
        )
        self.assertTrue(decision.run_tests)
        self.assertEqual(sleeps, [1.0, 2.0])

    def test_mergeability_becoming_ready_on_retry_pairs_successfully(self) -> None:
        detail_calls = 0

        def fetch(url: str) -> Any:
            nonlocal detail_calls
            if "/pulls?" in url:
                return [self._make_pr(mergeable=None, mergeable_state="unknown")]
            if "/pulls/56" in url:
                detail_calls += 1
                if detail_calls == 1:
                    return self._make_pr(mergeable=None, mergeable_state="unknown")
                return self._make_pr(mergeable=True, mergeable_state="clean")
            if "/actions/workflows/ci.yml/runs?" in url:
                return {"workflow_runs": [self._make_run(status="in_progress")]}
            raise AssertionError(f"Unexpected URL: {url}")

        decision = dedupe.should_run_push_tests(
            event_name="push",
            repository=self.REPO,
            ref=self.REF,
            ref_name=self.BRANCH,
            ref_protected=False,
            head_sha=self.SHA,
            fetch_json=fetch,
            retry_delays=(0.0, 0.0),
            sleep_fn=lambda _: None,
        )
        self.assertFalse(decision.run_tests)
        self.assertEqual(detail_calls, 2)

    def test_missing_cancelled_skipped_or_mismatched_pr_runs_fail_open(self) -> None:
        cases = [
            [],
            [self._make_run(status="completed", conclusion="cancelled")],
            [self._make_run(status="completed", conclusion="skipped")],
            [self._make_run(sha="deadbeef" * 5)],
            [self._make_run(repo="contributor/arcane-portal")],
            [self._make_run(pr_numbers=[999])],
            [self._make_run(pr_numbers=[])],
            [self._make_run(include_pull_requests=False)],
            [self._make_run(include_pr_base=False)],
            [self._make_run(status="completed", conclusion="success", base_sha=self.OLDER_BASE_SHA)],
            [self._make_run(status="completed", conclusion="success", base_ref="release/0.3")],
            [
                self._make_run(
                    run_id=1001,
                    status="completed",
                    conclusion="cancelled",
                    base_sha=self.BASE_SHA,
                ),
                self._make_run(
                    run_id=1000,
                    status="completed",
                    conclusion="success",
                    base_sha=self.OLDER_BASE_SHA,
                ),
            ],
            [self._make_run(run_id=500)],  # same as current_run_id
        ]
        pr = self._make_pr(mergeable=True, mergeable_state="clean")
        for runs in cases:
            sleeps: list[float] = []

            def fetch(url: str, _runs: list[dict[str, Any]] = runs) -> Any:
                if "/pulls?" in url:
                    return [pr]
                if "/pulls/56" in url:
                    return pr
                if "/actions/workflows/ci.yml/runs?" in url:
                    return {"workflow_runs": _runs}
                raise AssertionError(f"Unexpected URL: {url}")

            decision = dedupe.should_run_push_tests(
                event_name="push",
                repository=self.REPO,
                ref=self.REF,
                ref_name=self.BRANCH,
                ref_protected=False,
                head_sha=self.SHA,
                current_run_id="500",
                fetch_json=fetch,
                retry_delays=(1.0, 2.0),
                sleep_fn=sleeps.append,
            )
            self.assertTrue(decision.run_tests, f"Expected fail-open for runs={runs}")
            self.assertEqual(sleeps, [1.0, 2.0])

    def test_pr_detail_missing_base_target_fails_open(self) -> None:
        pr_without_base = self._make_pr(include_base=False)

        def fetch(url: str) -> Any:
            if "/pulls?" in url:
                return [self._make_pr()]
            if "/pulls/56" in url:
                return pr_without_base
            raise AssertionError(f"Should not query workflow runs without base target: {url}")

        decision = dedupe.should_run_push_tests(
            event_name="push",
            repository=self.REPO,
            ref=self.REF,
            ref_name=self.BRANCH,
            ref_protected=False,
            head_sha=self.SHA,
            fetch_json=fetch,
            retry_delays=(1.0,),
            sleep_fn=lambda _: None,
        )
        self.assertTrue(decision.run_tests)

    def test_skips_cancelled_and_stale_runs_to_pair_with_valid_current_run(self) -> None:
        runs_calls = 0
        pr = self._make_pr(mergeable=True, mergeable_state="clean")
        cancelled_current = self._make_run(
            run_id=1001,
            status="completed",
            conclusion="cancelled",
            base_sha=self.BASE_SHA,
        )
        stale_success = self._make_run(
            run_id=1000,
            status="completed",
            conclusion="success",
            base_sha=self.OLDER_BASE_SHA,
        )
        active_current = self._make_run(
            run_id=1002,
            status="queued",
            conclusion=None,
            base_sha=self.BASE_SHA,
        )

        def fetch(url: str) -> Any:
            nonlocal runs_calls
            if "/pulls?" in url:
                return [pr]
            if "/pulls/56" in url:
                return pr
            if "/actions/workflows/ci.yml/runs?" in url:
                runs_calls += 1
                if runs_calls == 1:
                    return {"workflow_runs": [cancelled_current, stale_success]}
                return {"workflow_runs": [cancelled_current, stale_success, active_current]}
            raise AssertionError(f"Unexpected URL: {url}")

        decision = dedupe.should_run_push_tests(
            event_name="push",
            repository=self.REPO,
            ref=self.REF,
            ref_name=self.BRANCH,
            ref_protected=False,
            head_sha=self.SHA,
            current_run_id="500",
            fetch_json=fetch,
            retry_delays=(0.0, 0.0),
            sleep_fn=lambda _: None,
        )
        self.assertFalse(decision.run_tests)
        self.assertEqual(runs_calls, 2)

    def test_fork_pr_or_stale_head_sha_in_pr_list_fails_open(self) -> None:
        for pr in [
            self._make_pr(repo="contributor/arcane-portal"),
            self._make_pr(sha="1111111111111111111111111111111111111111"),
        ]:
            decision = dedupe.should_run_push_tests(
                event_name="push",
                repository=self.REPO,
                ref=self.REF,
                ref_name=self.BRANCH,
                ref_protected=False,
                head_sha=self.SHA,
                fetch_json=lambda _url, _pr=pr: [_pr],
                retry_delays=(0.0,),
                sleep_fn=lambda _: None,
            )
            self.assertTrue(decision.run_tests)

    def test_lookup_errors_and_missing_token_fail_open(self) -> None:
        decision_no_token = dedupe.should_run_push_tests(
            event_name="push",
            repository=self.REPO,
            ref=self.REF,
            ref_name=self.BRANCH,
            ref_protected=False,
            head_sha=self.SHA,
            token="",
        )
        self.assertTrue(decision_no_token.run_tests)

        def fail_all(_url: str) -> Any:
            raise dedupe.GitHubLookupError("HTTP 503")

        decision_error = dedupe.should_run_push_tests(
            event_name="push",
            repository=self.REPO,
            ref=self.REF,
            ref_name=self.BRANCH,
            ref_protected=False,
            head_sha=self.SHA,
            fetch_json=fail_all,
        )
        self.assertTrue(decision_error.run_tests)

    def test_cli_writes_github_output_against_http_stub(self) -> None:
        routes: dict[str, tuple[int, Any]] = {}
        request_counts: dict[str, int] = {}

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self) -> None:  # noqa: N802
                path = self.path.split("?", 1)[0]
                request_counts[path] = request_counts.get(path, 0) + 1
                status, payload = routes.get(path, (404, {"message": "not found"}))
                body = json.dumps(payload).encode("utf-8")
                self.send_response(status)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def log_message(self, _format: str, *_args: Any) -> None:
                return

        server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            api_url = f"http://127.0.0.1:{server.server_port}"
            pr = self._make_pr(mergeable=True, mergeable_state="clean")
            pulls_path = f"/repos/{self.REPO}/pulls"
            pr_detail_path = f"/repos/{self.REPO}/pulls/56"
            runs_path = f"/repos/{self.REPO}/actions/workflows/ci.yml/runs"

            with tempfile.TemporaryDirectory() as tmp:
                output_file = Path(tmp) / "github_output.txt"
                env = {
                    **os.environ,
                    "GH_TOKEN": "stub-token",
                    "GITHUB_API_URL": api_url,
                    "GITHUB_EVENT_NAME": "push",
                    "GITHUB_REPOSITORY": self.REPO,
                    "GITHUB_REF": self.REF,
                    "GITHUB_REF_NAME": self.BRANCH,
                    "GITHUB_REF_PROTECTED": "false",
                    "GITHUB_SHA": self.SHA,
                    "GITHUB_RUN_ID": "500",
                    "GITHUB_OUTPUT": str(output_file),
                    "CI_DEDUPE_RETRY_DELAYS": "0,0",
                }

                def run_cli_case(
                    workflow_runs: list[dict[str, Any]],
                    *,
                    expected_output: str,
                    expected_runs_requests: int,
                ) -> None:
                    request_counts.clear()
                    output_file.write_text("", encoding="utf-8")
                    routes[pulls_path] = (200, [pr])
                    routes[pr_detail_path] = (200, pr)
                    routes[runs_path] = (200, {"workflow_runs": workflow_runs})

                    result = subprocess.run(
                        [sys.executable, str(DEDUPE_SCRIPT)],
                        env=env,
                        capture_output=True,
                        text=True,
                        check=True,
                    )
                    self.assertIn(expected_output, result.stdout)
                    self.assertEqual(output_file.read_text(encoding="utf-8").strip(), expected_output)
                    self.assertEqual(request_counts.get(runs_path, 0), expected_runs_requests)

                # Positive current pair: matching open, mergeable #56 and current base ref/SHA.
                run_cli_case(
                    [self._make_run(run_id=999, status="queued", base_sha=self.BASE_SHA)],
                    expected_output="run_tests=false",
                    expected_runs_requests=1,
                )

                # Uncertain case 1: pull_requests array is empty.
                run_cli_case(
                    [self._make_run(run_id=998, status="completed", conclusion="success", pr_numbers=[])],
                    expected_output="run_tests=true",
                    expected_runs_requests=3,
                )

                # Uncertain case 2: pull_requests field is absent.
                run_cli_case(
                    [
                        self._make_run(
                            run_id=997,
                            status="completed",
                            conclusion="success",
                            include_pull_requests=False,
                        )
                    ],
                    expected_output="run_tests=true",
                    expected_runs_requests=3,
                )

                # Uncertain case 3: only completed success links #56 to an older base SHA.
                run_cli_case(
                    [
                        self._make_run(
                            run_id=996,
                            status="completed",
                            conclusion="success",
                            base_sha=self.OLDER_BASE_SHA,
                        )
                    ],
                    expected_output="run_tests=true",
                    expected_runs_requests=3,
                )

                # Uncertain case 4: current-base run was cancelled, followed by older-base success.
                run_cli_case(
                    [
                        self._make_run(
                            run_id=1001,
                            status="completed",
                            conclusion="cancelled",
                            base_sha=self.BASE_SHA,
                        ),
                        self._make_run(
                            run_id=1000,
                            status="completed",
                            conclusion="success",
                            base_sha=self.OLDER_BASE_SHA,
                        ),
                    ],
                    expected_output="run_tests=true",
                    expected_runs_requests=3,
                )

                # Cancelled current-base + stale older-base followed by a valid current-base run
                # keeps looking and deduplicates.
                run_cli_case(
                    [
                        self._make_run(
                            run_id=1001,
                            status="completed",
                            conclusion="cancelled",
                            base_sha=self.BASE_SHA,
                        ),
                        self._make_run(
                            run_id=1000,
                            status="completed",
                            conclusion="success",
                            base_sha=self.OLDER_BASE_SHA,
                        ),
                        self._make_run(
                            run_id=1002,
                            status="in_progress",
                            conclusion=None,
                            base_sha=self.BASE_SHA,
                        ),
                    ],
                    expected_output="run_tests=false",
                    expected_runs_requests=1,
                )

                # API failure fails open to run_tests=true
                routes[pulls_path] = (500, {"message": "boom"})
                output_file.write_text("", encoding="utf-8")
                failed_lookup = subprocess.run(
                    [sys.executable, str(DEDUPE_SCRIPT)],
                    env=env,
                    capture_output=True,
                    text=True,
                    check=True,
                )
                self.assertIn("run_tests=true", failed_lookup.stdout)
                self.assertEqual(output_file.read_text(encoding="utf-8").strip(), "run_tests=true")
        finally:
            server.shutdown()
            server.server_close()


if __name__ == "__main__":
    unittest.main()
