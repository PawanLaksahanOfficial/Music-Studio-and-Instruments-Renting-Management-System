#!/usr/bin/env bash
set -euo pipefail

MODE="${1:?usage: teardown.sh <pause|destroy>}"
case "$MODE" in pause|destroy) ;; *) echo "usage: teardown.sh <pause|destroy>" >&2; exit 2 ;; esac
cd "$(dirname "$0")"

PROJECT_ID="$(terraform output -raw project_id)"
CLUSTER="$(terraform output -raw cluster_name 2>/dev/null || true)"
LOCATION="$(terraform output -raw cluster_location 2>/dev/null || true)"

if [[ -n "$CLUSTER" ]] && gcloud container clusters describe "$CLUSTER" --location "$LOCATION" --project "$PROJECT_ID" >/dev/null 2>&1; then
  gcloud container clusters get-credentials "$CLUSTER" --location "$LOCATION" --project "$PROJECT_ID" --dns-endpoint

  echo "==> Deleting Ingresses (frees the load balancer, forwarding rules and NEGs)"
  kubectl delete ingress --all --all-namespaces --wait=true --timeout=10m || true

  echo "==> Deleting PersistentVolumeClaims (frees the Prometheus disk)"
  kubectl delete namespace monitoring --wait=true --timeout=10m || true

  echo "==> Waiting for GKE to finish removing load balancer parts"
  for _ in $(seq 1 30); do
    left=$(gcloud compute network-endpoint-groups list --project "$PROJECT_ID" --format='value(name)' 2>/dev/null | grep -c '^k8s' || true)
    [[ "$left" == "0" ]] && break
    sleep 10
  done
fi

if [[ "$MODE" == "pause" ]]; then
  terraform destroy \
    -target=google_container_node_pool.default \
    -target=google_container_cluster.this \
    -target=google_compute_router_nat.nat \
    -target='google_compute_security_policy.edge'
else
  terraform destroy
fi

echo "==> Anything billable left behind? (each list should be empty)"
gcloud compute disks list --project "$PROJECT_ID" --format='table(name,zone,sizeGb)'
gcloud compute forwarding-rules list --project "$PROJECT_ID" --format='table(name,IPAddress)'
gcloud compute network-endpoint-groups list --project "$PROJECT_ID" --format='table(name,zone)'
gcloud compute instances list --project "$PROJECT_ID" --format='table(name,zone,status)'
