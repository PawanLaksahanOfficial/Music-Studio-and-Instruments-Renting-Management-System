#!/usr/bin/env bash
set -euo pipefail

ENVIRONMENT="${1:?usage: deploy.sh <staging|prod>}"
NAMESPACE="elvi-$ENVIRONMENT"
APP="elvi-$ENVIRONMENT"
BRANCH="env/$ENVIRONMENT"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SOURCE_SHA="${GITHUB_SHA:-$(git -C "$ROOT" rev-parse HEAD)}"
RUN_URL="${GITHUB_SERVER_URL:-https://github.com}/${GITHUB_REPOSITORY:-}/actions/runs/${GITHUB_RUN_ID:-}"
SYNC_TIMEOUT="${SYNC_TIMEOUT:-720}"
DEGRADED_GRACE="${DEGRADED_GRACE:-90}"

export GIT_AUTHOR_NAME="github-actions[bot]" GIT_COMMITTER_NAME="github-actions[bot]"
export GIT_AUTHOR_EMAIL="41898282+github-actions[bot]@users.noreply.github.com"
export GIT_COMMITTER_EMAIL="$GIT_AUTHOR_EMAIL"

WORKTREE="$(mktemp -d)"
cleanup() { git -C "$ROOT" worktree remove --force "$WORKTREE" > /dev/null 2>&1 || rm -rf "$WORKTREE"; }
trap cleanup EXIT

push_branch() {
  if [[ -n "${GITOPS_TOKEN:-}" ]]; then
    local auth
    auth="$(printf 'x-access-token:%s' "$GITOPS_TOKEN" | base64 | tr -d '\n')"
    git -C "$WORKTREE" -c "http.https://github.com/.extraheader=AUTHORIZATION: basic $auth" \
      push -q origin "HEAD:refs/heads/$BRANCH"
  else
    git -C "$WORKTREE" push -q origin "HEAD:refs/heads/$BRANCH"
  fi
}

app_state() {
  kubectl -n argocd get applications.argoproj.io "$APP" -o jsonpath='{.status.sync.revision}|{.status.sync.status}|{.status.health.status}|{.status.operationState.phase}|{.status.operationState.syncResult.revision}' 2>/dev/null || true
}

wait_for_sync() {
  local target="$1" deadline=$((SECONDS + SYNC_TIMEOUT)) last="" degraded_since="" rev sync health phase oprev
  echo "==> Waiting for Argo CD to sync $APP to ${target:0:7}"
  while (( SECONDS < deadline )); do
    IFS='|' read -r rev sync health phase oprev <<<"$(app_state)"
    if [[ "$rev" == "$target" && "$oprev" == "$target" ]]; then
      case "$phase" in
        Failed|Error)
          echo "::error::Argo CD sync of $APP failed" >&2
          kubectl -n argocd get applications.argoproj.io "$APP" -o jsonpath='{.status.operationState.message}{"\n"}' >&2 || true
          return 1 ;;
      esac
      if [[ "$sync" == "Synced" && "$health" == "Healthy" && "$phase" == "Succeeded" ]]; then
        echo "  $APP is Synced and Healthy at ${target:0:7}"
        return 0
      fi
      if [[ "$health" == "Degraded" && "$phase" == "Succeeded" ]]; then
        degraded_since="${degraded_since:-$SECONDS}"
        if (( SECONDS - degraded_since >= DEGRADED_GRACE )); then
          echo "::error::$APP has been Degraded for ${DEGRADED_GRACE}s after syncing ${target:0:7}" >&2
          kubectl -n argocd get applications.argoproj.io "$APP" -o jsonpath='{range .status.resources[?(@.health.status=="Degraded")]}{.kind}/{.name}: {.health.message}{"\n"}{end}' >&2 || true
          return 1
        fi
      else
        degraded_since=""
      fi
    fi
    local now="revision=${rev:0:7} sync=${sync:-?} health=${health:-?} operation=${phase:-none}"
    [[ "$now" != "$last" ]] && echo "  $now" && last="$now"
    sleep 10
  done
  echo "::error::Timed out after ${SYNC_TIMEOUT}s waiting for $APP" >&2
  kubectl -n argocd get applications.argoproj.io "$APP" -o jsonpath='{range .status.conditions[*]}{.type}: {.message}{"\n"}{end}' >&2 || true
  return 1
}

PUBLISHED=false
rollback() {
  echo "::error::Deployment to $NAMESPACE failed" >&2
  if [[ "$PUBLISHED" != true ]] || ! git -C "$WORKTREE" rev-parse -q --verify HEAD^ > /dev/null; then
    echo "Nothing to revert on $BRANCH from this run" >&2
    exit 1
  fi
  echo "==> Rolling back: reverting ${TARGET:0:7} on $BRANCH" >&2
  git -C "$WORKTREE" revert --no-edit HEAD > /dev/null
  push_branch
  wait_for_sync "$(git -C "$WORKTREE" rev-parse HEAD)" || echo "::error::Rollback of $APP did not converge, check Argo CD" >&2
  exit 1
}

echo "==> Preparing $BRANCH"
if git -C "$ROOT" fetch -q --no-tags --depth=1 origin "+refs/heads/$BRANCH:refs/remotes/origin/$BRANCH" 2> /dev/null; then
  git -C "$ROOT" worktree add -q --force -B "$BRANCH" "$WORKTREE" "origin/$BRANCH"
else
  echo "  $BRANCH does not exist yet, creating it"
  git -C "$ROOT" worktree add -q --detach "$WORKTREE"
  git -C "$WORKTREE" checkout -q --orphan "$BRANCH"
  git -C "$WORKTREE" rm -rfq .
fi

echo "==> Rendering $ENVIRONMENT"
"$ROOT/deploy/scripts/render.sh" "$ENVIRONMENT" > "$WORKTREE/manifests.yaml"
git -C "$WORKTREE" add manifests.yaml

if git -C "$WORKTREE" diff --cached --quiet; then
  echo "  No manifest changes for $ENVIRONMENT"
else
  git -C "$WORKTREE" commit -q -m "Deploy ${SOURCE_SHA:0:7} to $ENVIRONMENT" \
    -m "Source: $SOURCE_SHA" -m "api: $API_IMAGE" -m "web: $WEB_IMAGE" -m "Run: $RUN_URL"
  echo "==> Publishing to $BRANCH"
  push_branch
  PUBLISHED=true
fi
TARGET="$(git -C "$WORKTREE" rev-parse HEAD)"

wait_for_sync "$TARGET" || rollback

echo "==> Checking the rollout"
kubectl -n "$NAMESPACE" rollout status deployment/elvi-api --timeout=300s || rollback
kubectl -n "$NAMESPACE" rollout status deployment/elvi-web --timeout=180s || rollback

echo "==> Smoke testing"
"$ROOT/deploy/scripts/smoke-test.sh" "$NAMESPACE" || rollback

echo "==> $NAMESPACE is running ${TARGET:0:7} from $BRANCH:"
kubectl -n "$NAMESPACE" get deployment elvi-api elvi-web -o wide
