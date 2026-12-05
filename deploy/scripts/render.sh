#!/usr/bin/env bash
set -euo pipefail

ENVIRONMENT="${1:?usage: render.sh <staging|prod>}"
case "$ENVIRONMENT" in staging|prod) ;; *) echo "unknown environment: $ENVIRONMENT" >&2; exit 2 ;; esac

export APP_ENV="$ENVIRONMENT"
export PROD_DOMAIN="${PROD_DOMAIN:-}"
: "${GCP_PROJECT_ID:?}" "${GKE_CLUSTER:?}" "${GKE_LOCATION:?}" "${API_IMAGE:?}" "${WEB_IMAGE:?}"
if [[ "$ENVIRONMENT" == "prod" && -z "$PROD_DOMAIN" ]]; then echo "PROD_DOMAIN is required for prod" >&2; exit 2; fi

for image in "$API_IMAGE" "$WEB_IMAGE"; do
  [[ "$image" == *@sha256:* ]] || { echo "image must be pinned by digest: $image" >&2; exit 2; }
done

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

# shellcheck disable=SC2016
ALLOWED='${GCP_PROJECT_ID} ${APP_ENV} ${API_IMAGE} ${WEB_IMAGE} ${GKE_CLUSTER} ${GKE_LOCATION} ${PROD_DOMAIN}'
OUT="$(kubectl kustomize "$ROOT/deploy/k8s/overlays/$ENVIRONMENT" | envsubst "$ALLOWED")"

if grep -nE '\$\{[A-Z_]+\}' <<<"$OUT" >&2; then
  echo "unresolved placeholders in rendered manifests" >&2
  exit 1
fi

printf '%s\n' "$OUT"
