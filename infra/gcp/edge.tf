resource "google_compute_global_address" "prod" {
  name        = "elvi-prod-ip"
  description = "Production Ingress IP. Point the domain's A record here."
  depends_on  = [google_project_service.this]
}

resource "google_compute_ssl_policy" "modern" {
  name            = "elvi-ssl-policy"
  profile         = "MODERN"
  min_tls_version = "TLS_1_2"
  depends_on      = [google_project_service.this]
}

resource "google_compute_security_policy" "edge" {
  count = var.enable_cloud_armor ? 1 : 0

  name        = "elvi-edge-policy"
  description = "WAF and rate limits in front of the ELVI production Ingress"
  type        = "CLOUD_ARMOR"

  rule {
    priority    = 100
    action      = "throttle"
    description = "Login brute-force throttle"
    match {
      expr {
        expression = "request.method == 'POST' && request.path == '/api/auth/login'"
      }
    }
    rate_limit_options {
      conform_action = "allow"
      exceed_action  = "deny(429)"
      enforce_on_key = "IP"
      rate_limit_threshold {
        count        = 10
        interval_sec = 60
      }
    }
  }

  rule {
    priority    = 900
    action      = "deny(403)"
    description = "Known CVE probes (Log4j)"
    match {
      expr {
        expression = "evaluatePreconfiguredWaf('cve-canary')"
      }
    }
  }

  rule {
    priority    = 1000
    action      = "deny(403)"
    preview     = var.waf_preview
    description = "OWASP preconfigured WAF rules"
    match {
      expr {
        expression = join(" || ", [
          "evaluatePreconfiguredWaf('sqli-v33-stable', {'sensitivity': 1})",
          "evaluatePreconfiguredWaf('xss-v33-stable', {'sensitivity': 1})",
          "evaluatePreconfiguredWaf('lfi-v33-stable', {'sensitivity': 1})",
          "evaluatePreconfiguredWaf('rce-v33-stable', {'sensitivity': 1})",
        ])
      }
    }
  }

  rule {
    priority    = 2000
    action      = "throttle"
    description = "General per-IP rate limit"
    match {
      versioned_expr = "SRC_IPS_V1"
      config {
        src_ip_ranges = ["*"]
      }
    }
    rate_limit_options {
      conform_action = "allow"
      exceed_action  = "deny(429)"
      enforce_on_key = "IP"
      rate_limit_threshold {
        count        = 600
        interval_sec = 60
      }
    }
  }

  rule {
    priority    = 2147483647
    action      = "allow"
    description = "Default allow"
    match {
      versioned_expr = "SRC_IPS_V1"
      config {
        src_ip_ranges = ["*"]
      }
    }
  }

  depends_on = [google_project_service.this]
}
