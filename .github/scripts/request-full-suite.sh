#!/usr/bin/env bash
# Request native PR validation for the current same-repository PR revision.
set -euo pipefail

pr_number=${1:?Pass the pull request number}
[[ $pr_number =~ ^[1-9][0-9]*$ ]] || {
  echo "Invalid PR number" >&2
  exit 1
}
: "${GITHUB_REPOSITORY:?Repository is required}"

pr_path="repos/$GITHUB_REPOSITORY/pulls/$pr_number"
revision=${EXPECTED_SHA:?Expected head SHA is required}
base=${EXPECTED_BASE:?Expected base SHA is required}
base_ref=${EXPECTED_BASE_REF:?Expected base branch is required}
if [[ ! $revision =~ ^[0-9a-f]{40}$ || ! $base =~ ^[0-9a-f]{40}$ ]] ||
  ! git check-ref-format "refs/heads/$base_ref"; then
  echo "Invalid PR revision or target" >&2
  exit 1
fi

require_current_pr() {
  if ! gh api "$pr_path" | jq -e --arg repo "$GITHUB_REPOSITORY" --arg base "$base" --arg head "$revision" --arg ref "$base_ref" '
    .state == "open" and .head.repo.full_name == $repo and
    .base.ref == $ref and .base.sha == $base and .head.sha == $head
  ' > /dev/null; then
    echo "Cannot confirm the original open PR, repository, base and head" >&2
    exit 1
  fi
}

# Only a pull_request run can be promoted here. Rerunning it preserves its
# event and immutable merge revision, even if the branch moves in the meantime.
selector=$(dirname "${BASH_SOURCE[0]}")/flake_ci.py
latest_run() {
  gh api "repos/$GITHUB_REPOSITORY/actions/workflows/flake-check.yml/runs?head_sha=$revision&event=pull_request&per_page=100" --paginate --slurp |
    python3 -B "$selector" latest-run --snapshot "$pr_number" "$revision" "$base"
}

require_current_pr
result=
for attempt in {1..240}; do
  if ((attempt > 1)); then
    require_current_pr
  fi
  latest=$(latest_run)
  if jq -e '.status == "pending"' <<< "$latest" > /dev/null; then
    sleep 30
    continue
  fi
  run_id=$(jq -r '.id // empty' <<< "$latest")
  if [[ -z $run_id ]]; then
    # The formatter push may not have created the synchronize run yet.
    ((attempt < 13)) || break
    sleep 5
    continue
  fi
  number=$(jq -er '.run_attempt' <<< "$latest")
  candidate=
  jobs=$(gh api "repos/$GITHUB_REPOSITORY/actions/runs/$run_id/attempts/$number/jobs?per_page=100")
  if jq -e '.status == "completed"' <<< "$latest" > /dev/null; then
    if jq -e '.conclusion == "success"' <<< "$latest" > /dev/null &&
      jq -e '
        .jobs |
        def passed($name): any(.name == $name and .conclusion == "success");
        passed("flake-check") and passed("full-suite")
      ' <<< "$jobs" > /dev/null; then
      candidate=existing
    else
      candidate=rerun
    fi
  # The helper on main can be older than the PR's worker set. Reject any
  # skipped or failed job without enumerating the workers.
  elif jq -e '.status == "in_progress"' <<< "$latest" > /dev/null &&
    jq -e '.jobs | all(.conclusion == null or .conclusion == "success")' <<< "$jobs" > /dev/null; then
    classifier=$(jq -r '[.jobs[] | select(.name == "classify" and .conclusion == "success")] | last | .id // empty' <<< "$jobs")
    if [[ -n $classifier ]] && logs=$(gh api "repos/$GITHUB_REPOSITORY/actions/jobs/$classifier/logs") &&
      jq -Rse '
        split("\n") | any(
          sub("^[0-9T:Z.+-]+ "; "") | fromjson? | select(type == "object")
          | .full == true and .evaluate == true and .grouped == true and .lifecycle == true
            and all(.[] | select(type == "boolean"); .)
        )
      ' <<< "$logs" > /dev/null; then
      candidate=active
    fi
  fi

  if [[ -n $candidate ]]; then
    # Jobs and logs describe an immutable attempt. Another run or retry may
    # have taken precedence while we inspected them, even on the same SHA.
    require_current_pr
    current=$(latest_run)
    [[ $current == "$latest" ]] || continue
    if [[ $candidate == rerun ]]; then
      gh run rerun "$run_id" --repo "$GITHUB_REPOSITORY"
    fi
    result=$candidate
    break
  fi

  # A pending classifier, partial plan or failing worker cannot be rerun
  # until the attempt finishes. Never enqueue a competing dispatch.
  sleep 30
done

if [[ -z $result ]]; then
  echo "No eligible PR run available for $revision. Check Flake Check before merging." >&2
  exit 1
fi
require_current_pr
if [[ $result != rerun ]]; then
  echo "Using $result full validation for $revision (run $run_id)"
fi
if [[ -n ${GITHUB_OUTPUT:-} ]]; then
  {
    printf 'requested-sha=%s\n' "$revision"
    printf 'requested-base=%s\n' "$base"
    printf 'requested-base-ref=%s\n' "$base_ref"
  } >> "$GITHUB_OUTPUT"
fi
