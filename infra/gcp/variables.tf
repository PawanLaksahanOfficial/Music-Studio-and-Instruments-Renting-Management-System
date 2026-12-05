variable "project_id" {
  type        = string
  description = "Google Cloud project that hosts ELVI (created by bootstrap.sh)."

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]$", var.project_id))
    error_message = "project_id must be a valid project ID (6 to 30 lowercase letters, digits or hyphens)."
  }
}

variable "region" {
  type        = string
  description = "Region for the network, NAT and Artifact Registry. Mumbai is the closest region to Sri Lanka."
  default     = "asia-south1"
}

variable "zone" {
  type        = string
  description = "Zone for the cluster. A zonal cluster's management fee is covered by the GKE free tier."
  default     = "asia-south1-a"
}

variable "cluster_name" {
  type    = string
  default = "elvi-gke"
}

variable "node_machine_type" {
  type        = string
  description = "e2-medium (2 shared vCPU, 4 GB) fits the app plus Prometheus and Grafana on two nodes."
  default     = "e2-medium"
}

variable "min_nodes" {
  type    = number
  default = 2
}

variable "max_nodes" {
  type    = number
  default = 3
}

variable "use_spot_nodes" {
  type        = bool
  description = "Spot VMs cost roughly 60 to 90% less but can be reclaimed at any time. The app runs 2 replicas spread across nodes with PodDisruptionBudgets, so it survives losing one node."
  default     = true
}

variable "master_authorized_cidrs" {
  type        = list(string)
  description = "Networks allowed to reach the control plane's IP endpoint (for example your home IP as x.x.x.x/32). CI uses the IAM-protected DNS endpoint instead, so GitHub runner IPs never need allow-listing."
  default     = []
}

variable "github_repository" {
  type        = string
  description = "owner/name of the GitHub repository whose workflows may deploy."
  default     = "PawanLaksahanOfficial/Music-Studio-and-Instruments-Renting-Management-System"
}

variable "github_repository_id" {
  type        = string
  description = "Numeric GitHub repository ID. Trusting the ID (not the name) means a deleted-and-recreated repo with the same name can't inherit access."
  default     = "1300180477"
}

variable "github_owner_id" {
  type        = string
  description = "Numeric GitHub owner ID, for the same reason."
  default     = "304775886"
}

variable "environments" {
  type        = list(string)
  description = "App environments. Each gets its own namespace, secrets and Google service account."
  default     = ["staging", "prod"]
}

variable "enable_cloud_armor" {
  type        = bool
  description = "Create the Cloud Armor policy. Free-trial accounts have a Cloud Armor quota of 0, so set false there and rely on the app's own rate limiting. When true, also enable the cloud-armor component in deploy/k8s/overlays/prod."
  default     = true
}

variable "waf_preview" {
  type        = bool
  description = "Run the Cloud Armor OWASP rules in preview (log only). Review the logs for false positives, then set to false to enforce."
  default     = true
}

variable "billing_account_id" {
  type        = string
  description = "Billing account for the budget alert (gcloud billing accounts list). Leave empty to skip the budget."
  default     = ""
}

variable "monthly_budget" {
  type        = number
  description = "Monthly budget in the billing account's own currency. Alerts go to billing admins at 25%, 50%, 90% and 100%, and when the forecast passes 100%."
  default     = 40
}

variable "deletion_protection" {
  type        = bool
  description = "Protect the cluster from terraform destroy. Off by default because this environment is torn down between sessions to save credit."
  default     = false
}
