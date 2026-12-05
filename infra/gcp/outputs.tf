output "project_id" {
  value = var.project_id
}

output "cluster_name" {
  value = google_container_cluster.this.name
}

output "cluster_location" {
  value = google_container_cluster.this.location
}

output "get_credentials" {
  description = "Connect kubectl through the IAM-protected DNS endpoint."
  value       = "gcloud container clusters get-credentials ${google_container_cluster.this.name} --location ${google_container_cluster.this.location} --project ${var.project_id} --dns-endpoint"
}

output "nat_egress_ip" {
  description = "Add this single address to the MongoDB Atlas IP access list."
  value       = google_compute_address.nat.address
}

output "prod_ingress_ip" {
  description = "Point the production domain's A record at this address."
  value       = google_compute_global_address.prod.address
}

output "image_registry" {
  description = "Docker registry prefix for CI (GAR_REPOSITORY)."
  value       = "${google_artifact_registry_repository.images.location}-docker.pkg.dev/${var.project_id}/${google_artifact_registry_repository.images.repository_id}"
}

output "wif_provider" {
  description = "Full provider name for google-github-actions/auth (GCP_WIF_PROVIDER)."
  value       = google_iam_workload_identity_pool_provider.github.name
}

output "ci_pusher_service_account" {
  value = google_service_account.ci_pusher.email
}

output "deployer_service_accounts" {
  value = { for env, sa in google_service_account.deployer : env => sa.email }
}

output "secret_ids" {
  description = "Secrets that need a value added before the first deploy."
  value       = [for s in google_secret_manager_secret.app : s.secret_id]
}
