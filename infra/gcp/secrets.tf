locals {
  secret_names = ["mongo-uri", "jwt-secret"]

  env_secrets = {
    for pair in setproduct(var.environments, local.secret_names) :
    "${pair[0]}-${pair[1]}" => { env = pair[0], name = pair[1] }
  }
}

resource "google_secret_manager_secret" "app" {
  for_each = local.env_secrets

  secret_id = "elvi-${each.key}"

  labels = {
    env = each.value.env
  }

  replication {
    user_managed {
      replicas {
        location = var.region
      }
    }
  }

  depends_on = [google_project_service.this]
}

resource "google_secret_manager_secret_iam_member" "app_reader" {
  for_each = local.env_secrets

  secret_id = google_secret_manager_secret.app[each.key].id
  role      = "roles/secretmanager.secretAccessor"
  member    = google_service_account.secrets[each.value.env].member
}

resource "google_project_iam_audit_config" "secret_manager" {
  project = var.project_id
  service = "secretmanager.googleapis.com"

  audit_log_config {
    log_type = "DATA_READ"
  }
  audit_log_config {
    log_type = "ADMIN_READ"
  }
}
