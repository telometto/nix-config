#!/usr/bin/env bash
# Dispatch the full suite for the current same-repository PR revision.
set -euo pipefail

pr_number=${1:?Pass the pull request number}
[[ $pr_number =~ ^[1-9][0-9]*$ ]] || {
  echo "Invalid PR number" >&2
  exit 1
}
: "${GITHUB_REPOSITORY:?Repository is required}"

pr=$(gh api "repos/$GITHUB_REPOSITORY/pulls/$pr_number")
branch=$(jq -er '.head.ref' <<< "$pr")
revision=$(jq -er '.head.sha' <<< "$pr")
source_repo=$(jq -er '.head.repo.full_name' <<< "$pr")
state=$(jq -er '.state' <<< "$pr")

if [[ $source_repo != "$GITHUB_REPOSITORY" || $state != open ]]; then
  echo "Full validation requires an open, same-repository PR" >&2
  exit 1
fi
if [[ ! $revision =~ ^[0-9a-f]{40}$ ]]; then
  echo "Invalid PR revision" >&2
  exit 1
fi
if [[ -n ${EXPECTED_SHA:-} && $EXPECTED_SHA != "$revision" ]]; then
  echo "The PR has changed since the merge request; validate its latest revision" >&2
  exit 1
fi

# Only the latest run's suite can satisfy the required checks for this head.
# Never reuse an older success after a failed, partial, or unverifiable run.
# Classifier logs contain only the public selection plan; unavailable logs fall
# back to dispatch, never success.
reuse=false
if runs=$(gh api "repos/$GITHUB_REPOSITORY/actions/workflows/flake-check.yml/runs?head_sha=$revision&per_page=10"); then
  while IFS= read -r run_id; do
    if ! jobs=$(gh api "repos/$GITHUB_REPOSITORY/actions/runs/$run_id/jobs?filter=latest&per_page=100"); then
      continue
    fi
    if jq -e --argjson id "$run_id" '.workflow_runs | any(.id == $id and .status == "completed" and .conclusion == "success")' <<< "$runs" > /dev/null &&
      jq -e '[.jobs[] | select(.conclusion == "success") | .name] | contains(["flake-check", "full-suite"])' <<< "$jobs" > /dev/null; then
      reuse=true
      break
    fi
    # Full plans select both workers. Their terminal failures make the run
    # unusable before the dependent gates even start; pending work is reusable.
    if jq -e '.jobs | any((.name == "grouped" or .name == "lifecycle" or .name == "flake-check" or .name == "full-suite") and .conclusion != null and .conclusion != "success")' <<< "$jobs" > /dev/null; then
      continue
    fi
    # Only reuse active runs, not failed or cancelled attempts.
    if ! jq -e --argjson id "$run_id" '.workflow_runs | any(.id == $id and (.status == "in_progress" or .status == "queued" or .status == "waiting"))' <<< "$runs" > /dev/null; then
      continue
    fi
    classifier=$(jq -r '[.jobs[] | select(.name == "classify" and .conclusion == "success")] | last | .id // empty' <<< "$jobs")
    if [[ -n $classifier ]] && logs=$(gh api "repos/$GITHUB_REPOSITORY/actions/jobs/$classifier/logs"); then
      if jq -Rse '[split("\n")[] | sub("^[0-9T:Z.+-]+ "; "") | fromjson? | select(type == "object") | select(.full == true and .evaluate == true and .lifecycle == true)] | length > 0' <<< "$logs" > /dev/null; then
        reuse=true
        break
      fi
    fi
  done < <(jq -r '.workflow_runs | max_by(.id) | .id // empty' <<< "$runs")
fi

if [[ $reuse == true ]]; then
  echo "Using existing full validation for $revision (run $run_id)"
else
  gh workflow run flake-check.yml --repo "$GITHUB_REPOSITORY" \
    --ref "$branch" -f "expected_sha=$revision"
fi
if [[ -n ${GITHUB_OUTPUT:-} ]]; then
  printf 'requested-sha=%s\n' "$revision" >> "$GITHUB_OUTPUT"
fi
