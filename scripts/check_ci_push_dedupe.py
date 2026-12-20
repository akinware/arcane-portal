#!/usr/bin/env python3
"""Decide whether a branch push needs the full macOS CI run.

Fail-open by default (`run_tests=true`): only skip duplicate macOS work when we
positively establish BOTH an open, non-conflicted same-repo pull request at the
exact pushed head commit (with a known base ref and SHA) AND a corresponding
active or completed `pull_request` workflow run of `ci.yml` that explicitly
links that PR to its current base ref and SHA.
"""

from __future__ import annotations

import json
import math
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from dataclasses import dataclass
from typing import Any, Callable

DEFAULT_API_URL = "https://api.github.com"
DEFAULT_WORKFLOW_FILE = "ci.yml"
DEFAULT_RETRY_DELAYS = (3.0, 5.0, 7.0)
ACTIVE_RUN_STATUSES = frozenset({"queued", "in_progress", "waiting", "pending", "requested"})
COMPLETED_FULL_CONCLUSIONS = frozenset({"success", "failure"})


@dataclass(frozen=True)
class DedupeDecision:
    run_tests: bool
    reason: str


class GitHubLookupError(RuntimeError):
    """Raised when a GitHub API lookup fails or returns unexpected data."""


def _parse_bool(value: str | None) -> bool:
    return (value or "").strip().lower() in {"1", "true", "yes"}


def _parse_retry_delays(value: str | None) -> tuple[float, ...]:
    if value is None or not value.strip():
        return DEFAULT_RETRY_DELAYS
    delays: list[float] = []
    for part in value.split(","):
        stripped = part.strip()
        if not stripped:
            return DEFAULT_RETRY_DELAYS
        try:
            delay = float(stripped)
        except ValueError:
            return DEFAULT_RETRY_DELAYS
        if not math.isfinite(delay) or delay < 0:
            return DEFAULT_RETRY_DELAYS
        delays.append(delay)
    return tuple(delays)


def _is_int_id(value: Any) -> bool:
    return isinstance(value, int) and not isinstance(value, bool)


def _github_get_json(url: str, token: str, timeout: float = 10.0) -> Any:
    request = urllib.request.Request(
        url,
        headers={
            "Accept": "application/vnd.github+json",
            "Authorization": f"Bearer {token}",
            "X-GitHub-Api-Version": "2022-11-28",
            "User-Agent": "arcane-portal-ci-push-dedupe",
        },
        method="GET",
    )
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            status = getattr(response, "status", 200)
            if status != 200:
                raise GitHubLookupError(f"Unexpected HTTP {status} for {url}")
            body = response.read().decode("utf-8")
    except (urllib.error.URLError, TimeoutError, OSError, UnicodeDecodeError) as exc:
        raise GitHubLookupError(f"Request failed for {url}: {exc}") from exc

    try:
        return json.loads(body)
    except ValueError as exc:
        raise GitHubLookupError(f"Invalid JSON from {url}: {exc}") from exc


def _extract_branch_name(ref: str, ref_name: str) -> str:
    if ref.startswith("refs/heads/"):
        return ref[len("refs/heads/") :]
    return ref_name


def _is_matching_same_repo_pr(pr: Any, repository: str, branch: str, head_sha: str) -> bool:
    if not isinstance(pr, dict):
        return False
    if pr.get("state") != "open":
        return False
    if not _is_int_id(pr.get("number")):
        return False
    head = pr.get("head")
    if not isinstance(head, dict):
        return False
    head_repo = head.get("repo")
    if not isinstance(head_repo, dict):
        return False
    full_name = head_repo.get("full_name")
    if not isinstance(full_name, str) or full_name.lower() != repository.lower():
        return False
    return head.get("ref") == branch and head.get("sha") == head_sha


def _extract_pr_base_target(pr: Any) -> tuple[str, str] | None:
    if not isinstance(pr, dict):
        return None
    base = pr.get("base")
    if not isinstance(base, dict):
        return None
    base_ref = base.get("ref")
    base_sha = base.get("sha")
    if not isinstance(base_ref, str) or not base_ref:
        return None
    if not isinstance(base_sha, str) or not base_sha:
        return None
    return (base_ref, base_sha)


def _is_matching_pr_workflow_run(
    run: Any,
    repository: str,
    branch: str,
    head_sha: str,
    expected_pr_targets: dict[int, tuple[str, str]],
    current_run_id: str,
) -> bool:
    if not isinstance(run, dict):
        return False
    if run.get("event") != "pull_request":
        return False
    if run.get("head_sha") != head_sha or run.get("head_branch") != branch:
        return False
    if current_run_id and str(run.get("id", "")) == str(current_run_id):
        return False
    head_repo = run.get("head_repository")
    if not isinstance(head_repo, dict):
        return False
    full_name = head_repo.get("full_name")
    if not isinstance(full_name, str) or full_name.lower() != repository.lower():
        return False

    run_prs = run.get("pull_requests")
    if not isinstance(run_prs, list) or not run_prs:
        return False

    matched_pr = False
    for entry in run_prs:
        if not isinstance(entry, dict):
            continue
        pr_number = entry.get("number")
        if not _is_int_id(pr_number) or pr_number not in expected_pr_targets:
            continue
        entry_base = entry.get("base")
        if not isinstance(entry_base, dict):
            continue
        expected_base_ref, expected_base_sha = expected_pr_targets[pr_number]
        if entry_base.get("ref") != expected_base_ref or entry_base.get("sha") != expected_base_sha:
            continue
        entry_head = entry.get("head")
        if isinstance(entry_head, dict):
            if "sha" in entry_head and entry_head.get("sha") != head_sha:
                continue
            if "ref" in entry_head and entry_head.get("ref") != branch:
                continue
        matched_pr = True
        break

    if not matched_pr:
        return False

    status = run.get("status")
    conclusion = run.get("conclusion")
    if status in ACTIVE_RUN_STATUSES:
        return True
    return status == "completed" and conclusion in COMPLETED_FULL_CONCLUSIONS


def should_run_push_tests(
    *,
    event_name: str,
    repository: str,
    ref: str,
    ref_name: str,
    ref_protected: bool,
    head_sha: str,
    current_run_id: str = "",
    workflow_file: str = DEFAULT_WORKFLOW_FILE,
    api_url: str = DEFAULT_API_URL,
    token: str = "",
    fetch_json: Callable[[str], Any] | None = None,
    retry_delays: tuple[float, ...] = DEFAULT_RETRY_DELAYS,
    sleep_fn: Callable[[float], None] = time.sleep,
) -> DedupeDecision:
    if event_name != "push":
        return DedupeDecision(True, f"Event '{event_name}' is not a push; run full checks.")
    if ref == "refs/heads/main" or ref_protected:
        return DedupeDecision(True, f"Protected or main ref '{ref}' always runs full push checks.")
    if not ref.startswith("refs/heads/"):
        return DedupeDecision(True, f"Non-branch ref '{ref}'; run full checks.")

    branch = _extract_branch_name(ref, ref_name)
    if not repository or "/" not in repository or not branch or not head_sha:
        return DedupeDecision(True, "Missing repository, branch, or head SHA; run full checks.")

    if fetch_json is None:
        if not token:
            return DedupeDecision(True, "Missing GitHub token; fail open and run full checks.")

        def _default_fetch(url: str) -> Any:
            return _github_get_json(url, token)

        fetch_json = _default_fetch

    owner, repo_name = repository.split("/", 1)
    base_url = api_url.rstrip("/")
    pulls_query = urllib.parse.urlencode(
        {
            "state": "open",
            "head": f"{owner}:{branch}",
            "per_page": 100,
        }
    )
    pulls_url = f"{base_url}/repos/{owner}/{repo_name}/pulls?{pulls_query}"

    try:
        pulls_data = fetch_json(pulls_url)
    except Exception as exc:
        return DedupeDecision(True, f"Pull request lookup failed ({exc}); run full checks.")

    if not isinstance(pulls_data, list):
        return DedupeDecision(True, "Unexpected pull request lookup payload; run full checks.")

    matching_prs = [
        pr for pr in pulls_data if _is_matching_same_repo_pr(pr, repository, branch, head_sha)
    ]
    if not matching_prs:
        return DedupeDecision(
            True,
            f"No open same-repo PR matches {branch}@{head_sha[:12]}; run full branch push checks.",
        )

    matching_pr_numbers = {pr["number"] for pr in matching_prs}
    workflow_encoded = urllib.parse.quote(workflow_file, safe="")
    runs_query = urllib.parse.urlencode(
        {
            "event": "pull_request",
            "head_sha": head_sha,
            "per_page": 20,
        }
    )
    runs_url = (
        f"{base_url}/repos/{owner}/{repo_name}/actions/workflows/{workflow_encoded}/runs?{runs_query}"
    )

    last_uncertain_reason = (
        f"No active or completed pull_request run found for {branch}@{head_sha[:12]}."
    )
    attempts = len(retry_delays) + 1

    for attempt in range(attempts):
        all_mergeable = True
        expected_pr_targets: dict[int, tuple[str, str]] = {}
        for pr_number in sorted(matching_pr_numbers):
            pr_url = f"{base_url}/repos/{owner}/{repo_name}/pulls/{pr_number}"
            try:
                pr_detail = fetch_json(pr_url)
            except Exception as exc:
                return DedupeDecision(
                    True, f"PR #{pr_number} detail lookup failed ({exc}); run full checks."
                )

            if not _is_matching_same_repo_pr(pr_detail, repository, branch, head_sha):
                return DedupeDecision(
                    True,
                    f"PR #{pr_number} head no longer matches {branch}@{head_sha[:12]}; run full checks.",
                )

            base_target = _extract_pr_base_target(pr_detail)
            if base_target is None:
                return DedupeDecision(
                    True,
                    f"PR #{pr_number} detail missing base ref/SHA; run full checks.",
                )
            expected_pr_targets[pr_number] = base_target

            mergeable = pr_detail.get("mergeable")
            mergeable_state = pr_detail.get("mergeable_state")
            if mergeable is False or mergeable_state == "dirty":
                return DedupeDecision(
                    True,
                    f"PR #{pr_number} has merge conflicts (mergeable={mergeable}, state={mergeable_state}); run full push checks.",
                )
            if mergeable is not True or mergeable_state in {None, "", "unknown"}:
                all_mergeable = False
                last_uncertain_reason = (
                    f"PR #{pr_number} mergeability is still uncertain "
                    f"(mergeable={mergeable}, state={mergeable_state})."
                )
                break

        if all_mergeable:
            try:
                runs_data = fetch_json(runs_url)
            except Exception as exc:
                return DedupeDecision(
                    True, f"Workflow runs lookup failed ({exc}); run full checks."
                )

            if not isinstance(runs_data, dict) or not isinstance(
                runs_data.get("workflow_runs"), list
            ):
                return DedupeDecision(
                    True, "Unexpected workflow runs lookup payload; run full checks."
                )

            for run in runs_data["workflow_runs"]:
                if _is_matching_pr_workflow_run(
                    run,
                    repository=repository,
                    branch=branch,
                    head_sha=head_sha,
                    expected_pr_targets=expected_pr_targets,
                    current_run_id=current_run_id,
                ):
                    pr_list = ", ".join(f"#{n}" for n in sorted(expected_pr_targets))
                    return DedupeDecision(
                        False,
                        f"Skipping duplicate push test: paired with pull_request run "
                        f"{run.get('id')} ({run.get('status')}/{run.get('conclusion')}) "
                        f"for same-repo PR {pr_list} at {head_sha[:12]}.",
                    )

            last_uncertain_reason = (
                f"No active or completed pull_request run of {workflow_file} observed for "
                f"{branch}@{head_sha[:12]} matching current PR target."
            )

        if attempt < len(retry_delays):
            sleep_fn(retry_delays[attempt])

    return DedupeDecision(True, f"{last_uncertain_reason} Running full push checks.")


def write_github_output(output_path: str | None, decision: DedupeDecision) -> None:
    if not output_path:
        return
    value = "true" if decision.run_tests else "false"
    with open(output_path, "a", encoding="utf-8") as handle:
        handle.write(f"run_tests={value}\n")


def main() -> int:
    decision = should_run_push_tests(
        event_name=os.environ.get("GITHUB_EVENT_NAME", ""),
        repository=os.environ.get("GITHUB_REPOSITORY", ""),
        ref=os.environ.get("GITHUB_REF", ""),
        ref_name=os.environ.get("GITHUB_REF_NAME", ""),
        ref_protected=_parse_bool(os.environ.get("GITHUB_REF_PROTECTED")),
        head_sha=os.environ.get("GITHUB_SHA", ""),
        current_run_id=os.environ.get("GITHUB_RUN_ID", ""),
        workflow_file=os.environ.get("CI_WORKFLOW_FILE", DEFAULT_WORKFLOW_FILE),
        api_url=os.environ.get("GITHUB_API_URL", DEFAULT_API_URL),
        token=os.environ.get("GH_TOKEN", ""),
        retry_delays=_parse_retry_delays(os.environ.get("CI_DEDUPE_RETRY_DELAYS")),
    )
    write_github_output(os.environ.get("GITHUB_OUTPUT"), decision)
    print(f"run_tests={'true' if decision.run_tests else 'false'}: {decision.reason}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
