#!/usr/bin/env bash
set -euo pipefail

merge_checked() {
  local pr=$PR head=$HEAD_SHA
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
      [[ "$(gh api "repos/$GITHUB_REPOSITORY/commits/main" --jq .sha)" == "$GITHUB_SHA" ]]
      gh pr merge "$pr" --squash --match-head-commit "$head" \
        --body "Container-request: $REQUEST_ID $GITHUB_RUN_ID $GITHUB_RUN_ATTEMPT"
      exit 0
    fi
    sleep 20
  done

  echo "Checks did not pass before the deadline. Leaving PR $pr open."
}

if [[ "$1" == merge ]]; then
  merge_checked
  exit 0
fi
[[ "$1" == prepare && "$GITHUB_REF" == refs/heads/main ]]
[[ "$(gh api "repos/$GITHUB_REPOSITORY/commits/main" --jq .sha)" == "$GITHUB_SHA" ]]
current=$(sed -n 's/^ARG UPSTREAM_REF=//p' Dockerfile)
stable='^v[0-9]+\.[0-9]+\.[0-9]+$'
[[ "$current" =~ $stable ]]
base=$GITHUB_SHA
endpoint=latest
if [[ -n "$REQUESTED" ]]; then
  [[ "$GITHUB_EVENT_NAME" == workflow_dispatch && "$REQUESTED" =~ $stable ]]
  endpoint="tags/$REQUESTED"
fi
upstream=repos/hacan359/xerabora
release=$(gh api "$upstream/releases/$endpoint")
latest=$(jq -er 'select(.draft == false and .prerelease == false) | .tag_name' <<<"$release")
[[ "$latest" =~ $stable && "${REQUESTED:-$latest}" == "$latest" ]]

if [[ "$latest" == "$current" || "$(printf '%s\n' "$current" "$latest" | sort -V | tail -1)" == "$current" ]]; then
  if [[ -z "$REQUESTED" ]]; then
    echo "Dockerfile is up to date ($current)"
    exit 0
  fi
  echo 'backfill=true' >> "$GITHUB_OUTPUT"
  key="backfill-$GITHUB_RUN_ID-$GITHUB_RUN_ATTEMPT"
  pr=null
  head=
else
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
  pr=${pr##*/}
  [[ "$pr" =~ ^[1-9][0-9]*$ ]]
  info=$(gh api "repos/$GITHUB_REPOSITORY/pulls/$pr")
  head=$(jq -er --arg repo "$GITHUB_REPOSITORY" --arg branch "$branch" --arg base "$GITHUB_SHA" '
    select(.head.repo.full_name==$repo and .base.repo.full_name==$repo and .head.ref==$branch
      and .base.ref=="main" and .base.sha==$base and .state=="open" and .draft==false) | .head.sha' <<<"$info")
  git fetch --no-tags --depth=2 origin "refs/heads/$branch"
  [[ "$(git rev-parse FETCH_HEAD)" == "$head" ]]
  # Never mint a new request for a repair or auto-merge it on a subsequent check.
  base=$(git show -s --format=%P "$head")
  if [[ ! "$base" =~ ^[a-f0-9]{40}$ ]] ||
     [[ "$(git diff --name-only "$base" "$head")" != Dockerfile ]] ||
     ! git diff --quiet "$base" "$GITHUB_SHA" -- Dockerfile ||
     ! diff -q <(git show "$GITHUB_SHA:Dockerfile" | sed "s/^ARG UPSTREAM_REF=.*/ARG UPSTREAM_REF=$latest/") <(git show "$head:Dockerfile"); then
    echo 'PR differs from a clean bump. Retaining the original request for reviewed repair.'
    exit 0
  fi
  if [[ "$base" != "$GITHUB_SHA" ]]; then
    [[ "$(gh api "repos/$GITHUB_REPOSITORY/compare/$base...$GITHUB_SHA" --jq .merge_base_commit.sha)" == "$base" ]]
  fi
  key="pr-$pr-$head"
  printf 'pr=%s\nhead=%s\n' "$pr" "$head" >> "$GITHUB_OUTPUT"
fi

object=$(gh api "$upstream/git/ref/tags/$latest" --jq .object)
if [[ "$(jq -r .type <<<"$object")" == tag ]]; then
  object=$(gh api "$upstream/git/tags/$(jq -r .sha <<<"$object")" --jq .object)
fi
commit=$(jq -er 'select(.type=="commit") | .sha' <<<"$object")
[[ "$commit" =~ ^[0-9a-f]{40}$ ]]
jq -n --arg base "$base" --argjson pr "$pr" --arg head "$head" --arg tag "$latest" --arg commit "$commit" \
  --argjson release "$(jq .id <<<"$release")" '{
    repository:env.GITHUB_REPOSITORY_ID, base:$base, producer:env.GITHUB_SHA, event:env.GITHUB_EVENT_NAME,
    run:(env.GITHUB_RUN_ID|tonumber), attempt:(env.GITHUB_RUN_ATTEMPT|tonumber),
    pr:$pr, head:$head, release:{id:$release,tag:$tag,commit:$commit}
  }' > "$RUNNER_TEMP/request.json"
echo "name=container-request-v1-$key" >> "$GITHUB_OUTPUT"
