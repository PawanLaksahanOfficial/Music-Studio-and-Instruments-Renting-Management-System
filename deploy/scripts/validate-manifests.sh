#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUT="${1:-$(mktemp -d)}"
mkdir -p "$OUT"

KUBECONFORM_IMAGE="ghcr.io/yannh/kubeconform:v0.8.0-alpine@sha256:6b90a5f23d846140ce0194fe050b1995e546eba938f3a6bf10c039dd5e24588f"

export GCP_PROJECT_ID="elvi-ci-check" GKE_CLUSTER="elvi-gke" GKE_LOCATION="asia-south1-a"
export PROD_DOMAIN="elvi.example.com"
FAKE_DIGEST="sha256:$(printf '0%.0s' {1..64})"
export API_IMAGE="asia-south1-docker.pkg.dev/elvi-ci-check/elvi/api@$FAKE_DIGEST"
export WEB_IMAGE="asia-south1-docker.pkg.dev/elvi-ci-check/elvi/web@$FAKE_DIGEST"

for env in staging prod; do
  "$ROOT/deploy/scripts/render.sh" "$env" > "$OUT/$env.yaml"
  echo "rendered $env: $(grep -c '^kind:' "$OUT/$env.yaml") objects"
done

PLATFORM="$OUT-platform"
mkdir -p "$PLATFORM"
# shellcheck disable=SC2016
{ cat "$ROOT/deploy/platform/argocd/project.yaml"; echo "---"; cat "$ROOT/deploy/platform/argocd/applications.yaml"; } \
  | GITOPS_REPO="https://github.com/example/elvi.git" envsubst '${GITOPS_REPO}' > "$PLATFORM/argocd.yaml"
# shellcheck disable=SC2016
GCP_PROJECT_ID="elvi-ci-check" envsubst '${GCP_PROJECT_ID}' < "$ROOT/deploy/platform/rbac-deployers.yaml" > "$PLATFORM/rbac.yaml"

docker run --rm -v "$OUT:/manifests:ro" -v "$PLATFORM:/platform:ro" "$KUBECONFORM_IMAGE" \
  -strict -summary -kubernetes-version 1.34.0 \
  -schema-location default \
  -schema-location 'https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json' \
  /manifests/staging.yaml /manifests/prod.yaml /platform/argocd.yaml /platform/rbac.yaml
