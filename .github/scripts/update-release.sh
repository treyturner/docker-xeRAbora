#!/usr/bin/env bash
set -euo pipefail

current=$(sed -n 's/^ARG UPSTREAM_REF=//p' Dockerfile)
latest=$(curl -fsS --retry 3 https://api.github.com/repos/hacan359/xerabora/releases/latest |
  jq -er '.tag_name')

release_pattern='^v[0-9]+\.[0-9]+\.[0-9]+$'
if [[ ! "$current" =~ $release_pattern || ! "$latest" =~ $release_pattern ]]; then
  echo "Expected stable release tags, got Dockerfile=$current and upstream=$latest" >&2
  exit 1
fi

if [[ "$current" == "$latest" || "$(printf '%s\n' "$current" "$latest" | sort -V | tail -n 1)" == "$current" ]]; then
  echo "Dockerfile is up to date ($current)"
  exit 0
fi

branch="automation/xerabora-$latest"
existing=$(gh pr list --base main --head "$branch" --state all \
  --json number,state,isCrossRepository --jq 'first(.[] | select(.isCrossRepository == false)) // {}')
pr=$(jq -r '.number // empty' <<<"$existing")

if [[ -n "$pr" && "$(jq -r '.state' <<<"$existing")" != OPEN ]]; then
  echo "Release PR #$pr is already closed"
  exit 0
fi

if [[ -z "$pr" ]]; then
  remote_ref="refs/heads/$branch"
  if [[ -z "$(git ls-remote --heads origin "$remote_ref")" ]]; then
    sed -i "s/^ARG UPSTREAM_REF=.*/ARG UPSTREAM_REF=$latest/" Dockerfile
    git -c user.name='github-actions[bot]' \
        -c user.email='41898282+github-actions[bot]@users.noreply.github.com' \
        commit -am "Update xeRAbora to $latest"
    git push origin "HEAD:$remote_ref"
  fi
  printf -v body 'Updates the default build tag from `%s` to [`%s`](https://github.com/hacan359/xerabora/releases/tag/%s).' \
    "$current" "$latest" "$latest"
  pr=$(gh pr create --base main --head "$branch" \
    --title "Update xeRAbora to $latest" \
    --body "$body")
fi

head=$(gh pr view "$pr" --json headRefOid --jq .headRefOid)
dockerfile=$(gh api "repos/$GITHUB_REPOSITORY/contents/Dockerfile?ref=$head" --jq .content | base64 --decode)
if [[ "$(sed -n 's/^ARG UPSTREAM_REF=//p' <<<"$dockerfile")" != "$latest" ]]; then
  echo "PR $pr no longer sets UPSTREAM_REF to $latest" >&2
  exit 1
fi

# Allow time for checks to appear after creating the PR. Match the check by
# workflow and job so a missing, skipped, or unrelated check cannot authorize a merge.
for ((attempt=0; attempt<50; attempt++)); do
  status=$(GH_TOKEN="$CHECKS_TOKEN" gh pr view "$pr" --json state,headRefOid,statusCheckRollup)
  if ! jq -e --arg head "$head" '.state == "OPEN" and .headRefOid == $head' <<<"$status" >/dev/null; then
    echo "PR $pr changed while waiting for checks"
    exit 0
  fi

  if jq -e '.statusCheckRollup | any(
    . as $check | ($check.conclusion // $check.state) as $result |
    ["FAILURE", "ERROR", "CANCELLED", "TIMED_OUT", "ACTION_REQUIRED", "STALE", "STARTUP_FAILURE"] | index($result) != null
  )' <<<"$status" >/dev/null; then
    echo "Checks failed. Leaving PR $pr open for inspection."
    exit 0
  fi

  if jq -e '.statusCheckRollup |
    any(.workflowName == "Pull request" and .name == "Build and test" and .conclusion == "SUCCESS") and
    all((.conclusion // .state) as $result | ["SUCCESS", "NEUTRAL", "SKIPPED"] | index($result) != null)
  ' <<<"$status" >/dev/null; then
    gh pr merge "$pr" --squash --match-head-commit "$head"
    exit 0
  fi
  sleep 20
done

echo "Checks did not pass before the deadline. Leaving PR $pr open."
