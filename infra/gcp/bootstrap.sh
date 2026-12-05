#!/usr/bin/env bash
set -euo pipefail

PROJECT_ID="${1:?usage: bootstrap.sh <project-id> <billing-account-id> [organization-id]}"
BILLING_ACCOUNT="${2:?billing account id required (gcloud billing accounts list)}"
ORG_ID="${3:-}"
REGION="${REGION:-asia-south1}"
BUCKET="${PROJECT_ID}-tfstate"
HERE="$(cd "$(dirname "$0")" && pwd)"

if ! gcloud projects describe "$PROJECT_ID" >/dev/null 2>&1; then
  echo "Creating project $PROJECT_ID"
  if [[ -n "$ORG_ID" ]]; then
    gcloud projects create "$PROJECT_ID" --name="ELVI GKE" --organization="$ORG_ID"
  else
    gcloud projects create "$PROJECT_ID" --name="ELVI GKE"
  fi
fi

echo "Linking billing account"
gcloud billing projects link "$PROJECT_ID" --billing-account="$BILLING_ACCOUNT" >/dev/null

echo "Enabling the APIs Terraform needs before it can manage the rest"
gcloud services enable storage.googleapis.com serviceusage.googleapis.com \
  cloudresourcemanager.googleapis.com cloudbilling.googleapis.com --project="$PROJECT_ID"

if ! gcloud storage buckets describe "gs://$BUCKET" --project="$PROJECT_ID" >/dev/null 2>&1; then
  echo "Creating state bucket gs://$BUCKET"
  gcloud storage buckets create "gs://$BUCKET" --project="$PROJECT_ID" --location="$REGION" \
    --uniform-bucket-level-access --public-access-prevention
  gcloud storage buckets update "gs://$BUCKET" --versioning
fi

cat > "$HERE/backend.hcl" <<EOF
bucket = "$BUCKET"
prefix = "elvi/gke"
EOF

echo "Done. Next: cd infra/gcp && terraform init -backend-config=backend.hcl"
