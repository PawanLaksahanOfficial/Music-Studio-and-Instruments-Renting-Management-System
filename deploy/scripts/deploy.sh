#!/usr/bin/env bash
set -euo pipefail

ENVIRONMENT="${1:?usage: deploy.sh <staging|prod>}"
NAMESPACE="elvi-$ENVIRONMENT"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
RENDERED="$(mktemp)"
trap 'rm -f "$RENDERED"' EXIT

"$ROOT/deploy/scripts/render.sh" "$ENVIRONMENT" > "$RENDERED"

echo "==> Validating against the cluster (server-side dry run)"
kubectl apply --dry-run=server -f "$RENDERED" > /dev/null

echo "==> Applying to $NAMESPACE"
kubectl apply -f "$RENDERED"

rollback() {
  echo "::error::Deployment to $NAMESPACE failed, rolling back" >&2
  kubectl -n "$NAMESPACE" rollout undo deployment/elvi-api || true
  kubectl -n "$NAMESPACE" rollout undo deployment/elvi-web || true
  kubectl -n "$NAMESPACE" rollout status deployment/elvi-api --timeout=180s || true
  kubectl -n "$NAMESPACE" rollout status deployment/elvi-web --timeout=180s || true
  exit 1
}

echo "==> Waiting for the rollout"
kubectl -n "$NAMESPACE" rollout status deployment/elvi-api --timeout=300s || rollback
kubectl -n "$NAMESPACE" rollout status deployment/elvi-web --timeout=180s || rollback

echo "==> Smoke testing"
"$ROOT/deploy/scripts/smoke-test.sh" "$NAMESPACE" || rollback

echo "==> $NAMESPACE is running:"
kubectl -n "$NAMESPACE" get deployment elvi-api elvi-web -o wide
