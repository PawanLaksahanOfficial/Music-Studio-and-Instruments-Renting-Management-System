resource "google_iam_workload_identity_pool" "github" {
  workload_identity_pool_id = "github"
  display_name              = "GitHub Actions"
  depends_on                = [google_project_service.this]
}

resource "google_iam_workload_identity_pool_provider" "github" {
  #checkov:skip=CKV_GCP_125:The condition pins the immutable numeric repository and owner IDs, which is stricter than the repository-name match this check looks for.
  workload_identity_pool_id          = google_iam_workload_identity_pool.github.workload_identity_pool_id
  workload_identity_pool_provider_id = "github-actions"
  display_name                       = "GitHub Actions OIDC"

  oidc {
    issuer_uri = "https://token.actions.githubusercontent.com"
  }

  attribute_mapping = {
    "google.subject"                = "assertion.sub"
    "attribute.repository"          = "assertion.repository"
    "attribute.repository_id"       = "assertion.repository_id"
    "attribute.repository_owner_id" = "assertion.repository_owner_id"
    "attribute.ref"                 = "assertion.ref"
    "attribute.environment"         = "has(assertion.environment) ? assertion.environment : 'none'"
  }

  attribute_condition = "assertion.repository_id == '${var.github_repository_id}' && assertion.repository_owner_id == '${var.github_owner_id}'"
}

locals {
  pool = google_iam_workload_identity_pool.github.name
}

resource "google_service_account" "ci_pusher" {
  account_id   = "elvi-ci-pusher"
  display_name = "ELVI CI image pusher"
  depends_on   = [google_project_service.this]
}

resource "google_service_account_iam_member" "ci_pusher_wif" {
  service_account_id = google_service_account.ci_pusher.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "principalSet://iam.googleapis.com/${local.pool}/attribute.ref/refs/heads/main"
}

resource "google_artifact_registry_repository_iam_member" "ci_pusher_write" {
  location   = google_artifact_registry_repository.images.location
  repository = google_artifact_registry_repository.images.name
  role       = "roles/artifactregistry.writer"
  member     = google_service_account.ci_pusher.member
}

resource "google_service_account" "deployer" {
  for_each = toset(var.environments)

  account_id   = "elvi-deploy-${each.key}"
  display_name = "ELVI ${each.key} deployer"
  depends_on   = [google_project_service.this]
}

resource "google_service_account_iam_member" "deployer_wif" {
  for_each = toset(var.environments)

  service_account_id = google_service_account.deployer[each.key].name
  role               = "roles/iam.workloadIdentityUser"
  member             = "principalSet://iam.googleapis.com/${local.pool}/attribute.environment/${each.key}"
}

resource "google_project_iam_member" "deployer_cluster_viewer" {
  for_each = toset(var.environments)

  project = var.project_id
  role    = "roles/container.clusterViewer"
  member  = google_service_account.deployer[each.key].member
}

resource "google_artifact_registry_repository_iam_member" "deployer_read" {
  for_each = toset(var.environments)

  location   = google_artifact_registry_repository.images.location
  repository = google_artifact_registry_repository.images.name
  role       = "roles/artifactregistry.reader"
  member     = google_service_account.deployer[each.key].member
}
