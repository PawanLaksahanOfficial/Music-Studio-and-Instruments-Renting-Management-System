data "google_project" "this" {
  project_id = var.project_id
}

resource "google_service_account" "nodes" {
  account_id   = "elvi-gke-nodes"
  display_name = "ELVI GKE nodes"
  depends_on   = [google_project_service.this]
}

resource "google_project_iam_member" "nodes_default" {
  project = var.project_id
  role    = "roles/container.defaultNodeServiceAccount"
  member  = google_service_account.nodes.member
}

resource "google_artifact_registry_repository_iam_member" "nodes_pull" {
  location   = google_artifact_registry_repository.images.location
  repository = google_artifact_registry_repository.images.name
  role       = "roles/artifactregistry.reader"
  member     = google_service_account.nodes.member
}

resource "google_service_account" "secrets" {
  for_each = toset(var.environments)

  account_id   = "elvi-${each.key}-secrets"
  display_name = "ELVI ${each.key} secret reader (External Secrets Operator)"
  depends_on   = [google_project_service.this]
}

resource "google_service_account_iam_member" "secrets_workload_identity" {
  for_each = toset(var.environments)

  service_account_id = google_service_account.secrets[each.key].name
  role               = "roles/iam.workloadIdentityUser"
  member             = "serviceAccount:${var.project_id}.svc.id.goog[elvi-${each.key}/elvi-secrets-reader]"

  depends_on = [google_container_cluster.this]
}
