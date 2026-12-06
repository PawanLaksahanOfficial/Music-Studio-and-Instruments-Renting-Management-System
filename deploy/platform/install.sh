#!/usr/bin/env bash
set -euo pipefail

: "${GCP_PROJECT_ID:?set GCP_PROJECT_ID}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

KPS_VERSION="${KPS_VERSION:-94.5.0}"
ESO_VERSION="${ESO_VERSION:-2.15.0}"
ARGOCD_VERSION="${ARGOCD_VERSION:-10.20.4}"
GITOPS_REPO="${GITOPS_REPO:-https://github.com/PawanLaksahanOfficial/Music-Studio-and-Instruments-Renting-Management-System.git}"
export GITOPS_REPO

echo "==> Namespaces (Pod Security Standards) and CI deployer RBAC"
kubectl apply -f "$ROOT/namespaces.yaml"
# shellcheck disable=SC2016
envsubst '${GCP_PROJECT_ID}' < "$ROOT/rbac-deployers.yaml" | kubectl apply -f -

helm repo add external-secrets https://charts.external-secrets.io > /dev/null
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts > /dev/null
helm repo add argo https://argoproj.github.io/argo-helm > /dev/null
helm repo update > /dev/null

echo "==> External Secrets Operator $ESO_VERSION"
helm upgrade --install external-secrets external-secrets/external-secrets \
  --namespace external-secrets --version "$ESO_VERSION" \
  --values "$ROOT/values/external-secrets.yaml" --wait --timeout 10m

echo "==> kube-prometheus-stack $KPS_VERSION (Prometheus, Alertmanager, Grafana)"
helm upgrade --install kube-prometheus-stack prometheus-community/kube-prometheus-stack \
  --namespace monitoring --version "$KPS_VERSION" \
  --values "$ROOT/values/kube-prometheus-stack.yaml" --wait --timeout 15m

echo "==> ELVI SLO alerts and Grafana dashboard"
kubectl apply -f "$ROOT/monitoring/elvi-alerts.yaml"
kubectl -n monitoring create configmap elvi-dashboard \
  --from-file=elvi-dashboard.json="$ROOT/monitoring/elvi-dashboard.json" \
  --dry-run=client -o yaml \
  | kubectl label --local -f - grafana_dashboard=1 -o yaml \
  | kubectl apply -f -

echo "==> Argo CD $ARGOCD_VERSION"
helm upgrade --install argocd argo/argo-cd \
  --namespace argocd --version "$ARGOCD_VERSION" \
  --values "$ROOT/values/argo-cd.yaml" --wait --timeout 10m

echo "==> Argo CD project and applications (source: $GITOPS_REPO)"
# shellcheck disable=SC2016
envsubst '${GITOPS_REPO}' < "$ROOT/argocd/project.yaml" | kubectl apply -f -
# shellcheck disable=SC2016
envsubst '${GITOPS_REPO}' < "$ROOT/argocd/applications.yaml" | kubectl apply -f -

echo
echo "Platform ready. Grafana: kubectl -n monitoring port-forward svc/kube-prometheus-stack-grafana 3000:80"
echo "Grafana admin password: kubectl -n monitoring get secret kube-prometheus-stack-grafana -o jsonpath='{.data.admin-password}' | base64 -d"
echo "Argo CD: kubectl -n argocd port-forward svc/argocd-server 8443:443, then https://localhost:8443 as admin"
echo "Argo CD admin password: kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d"
