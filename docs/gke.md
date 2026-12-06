# ELVI on Google Kubernetes Engine

ELVI runs as two containers (API and web) on a small GKE cluster. Terraform builds the cloud
side, a GitHub Actions pipeline gates and signs every change, Argo CD deploys it from Git, and
Prometheus and Grafana watch it against SLOs.

- [Architecture](#architecture)
- [Cost](#cost)
- [CI/CD pipeline](#cicd-pipeline)
- [GitOps with Argo CD](#gitops-with-argo-cd)
- [Security decisions](#security-decisions)
- [Observability](#observability)
- [First-time setup](#first-time-setup)
- [Day to day](#day-to-day)
- [Runbook](#runbook)

## Architecture

```mermaid
flowchart LR
  user([Browser]) -->|HTTPS| lb["Global HTTPS load balancer<br/>Cloud Armor WAF · managed TLS cert<br/>static IP elvi-prod-ip"]

  subgraph vpc["VPC elvi-vpc · asia-south1"]
    subgraph gke["GKE Standard, zonal, private spot nodes"]
      subgraph prod["namespace elvi-prod"]
        web["elvi-web<br/>nginx + SPA"]
        api["elvi-api<br/>Express"]
        cron["CronJobs<br/>mark-overdue · due-reminders"]
        es["ExternalSecret"]
      end
      staging["namespace elvi-staging<br/>(same, 1 replica, no public LB)"]
      subgraph mon["namespace monitoring"]
        prom["Prometheus"] --> graf["Grafana"]
        prom --> am["Alertmanager"]
      end
      eso["External Secrets Operator"]
      argo["Argo CD<br/>namespace argocd"]
    end
    nat["Cloud NAT<br/>static IP elvi-nat-ip"]
  end

  lb -->|"/"| web
  lb -->|"/api"| api
  prom -.->|scrape :9464| api
  api --> nat
  cron --> nat
  nat -->|"only IP on the allow-list"| atlas[("MongoDB Atlas")]
  eso -->|Workload Identity| sm["Secret Manager"]
  eso --> es

  gha["GitHub Actions"] -->|"OIDC → WIF<br/>push signed images"| ar["Artifact Registry"]
  gha -->|"commit rendered manifests"| git[("env/staging · env/prod<br/>branches")]
  argo -->|"poll every 60 s"| git
  argo -->|"sync, prune, self-heal"| prod
  argo --> staging
  gha -.->|"OIDC → WIF, read only<br/>wait for sync, smoke test"| gke
  ar --> gke
```

| Piece | Where it's defined |
|---|---|
| Project bootstrap (project, billing link, state bucket) | `infra/gcp/bootstrap.sh` |
| Network, NAT, GKE, IAM, WIF, registry, secrets, edge, budget | `infra/gcp/*.tf` |
| App manifests (Kustomize base + `staging` / `prod` overlays) | `deploy/k8s/` |
| Cluster platform: namespaces, deployer RBAC, Argo CD, External Secrets, Prometheus, Grafana, alerts, dashboard | `deploy/platform/` |
| Argo CD project and applications | `deploy/platform/argocd/` |
| Render, publish to Git, wait for Argo CD, smoke test, roll back | `deploy/scripts/` |
| Pipeline | `.github/workflows/ci-cd.yml`, `deploy.yml` |

Things that changed in the app for Kubernetes:

- **Metrics:** Prometheus metrics are served on a separate port (`METRICS_PORT=9464`) that the load balancer never routes to.
- **Scheduled jobs:** these now run as Kubernetes CronJobs (`dist/scripts/job.js`), not in-process (`CRON_ENABLED=false`). They run once per schedule however many API replicas there are, and a failed run is visible.
- **Proxy trust:** `TRUST_PROXY=2`, because the Google load balancer appends two `X-Forwarded-For` entries.
- **Health checks:** `/healthz` (liveness) and `/readyz` (readiness, which checks MongoDB) drive the probes.

## Cost

Prices are approximate for asia-south1. The GKE free tier covers one zonal cluster's
management fee, so we pay only for what runs on it.

| Item | Always on, per month |
|---|---|
| 2 to 3 × e2-medium **spot** nodes (autoscaled; the platform with Argo CD usually needs 3) | ~$18 to $27 |
| Global load balancer (forwarding rules) | ~$18 |
| Cloud Armor (1 policy, 5 rules) | ~$10 |
| Cloud NAT + its static IP | ~$6 |
| Disks (2 × 30 GB boot, 8 GB Prometheus) | ~$4 |
| GKE management fee, logging, Secret Manager, Artifact Registry | $0 (free tiers) |
| **Total** | **~$55 to $65, about $2 a day** |

To make free-trial credit last, run it in **sessions**:

```bash
cd infra/gcp
terraform apply                    # ~10 min, then deploy/platform/install.sh
./teardown.sh pause                # leaves only the two static IPs: ~$0.50 a day
./teardown.sh destroy              # everything, $0
```

`pause` keeps both IPs, so DNS and the Atlas allow-list stay valid between sessions. A
**budget** (`monthly_budget`, default 40) emails the billing admins at 25%, 50%, 90% and 100%,
and when the month's forecast passes 100%. It counts usage before credits, so it tracks how fast
the credit is being used.

## CI/CD pipeline

Every pull request and every push to `main` runs the same gates. Only `main` publishes and deploys.

| Gate | Fails the build when |
|---|---|
| gitleaks | a secret is committed |
| Backend | `npm audit` finds a high or critical production advisory; type errors; a failing test; **coverage drops below the ratchet** in `vitest.config.mts` |
| Frontend | `npm audit` (high or critical); ESLint; type errors; the build fails |
| Terraform | `fmt` isn't clean; `validate` fails |
| Manifests | either overlay fails to render, or any object (CRDs included) fails schema validation with kubeconform |
| Checkov | a Terraform or Kubernetes misconfiguration isn't fixed or explicitly accepted. Each accepted one is skipped inline, with its reason, next to the resource. |
| hadolint, shellcheck, actionlint | Dockerfile, shell script or workflow problems |
| Trivy | an image has a HIGH or CRITICAL vulnerability with a fix available |

Then, on `main` only:

1. **Push.** The scanned build is pushed from the same layer cache, with an SBOM and SLSA provenance attached. Tags are immutable and unique per run.
2. **Sign.** cosign signs both images keylessly. The signature records that *this repository's `ci-cd.yml` on `main`* built them.
3. **Deploy to staging.** The signatures are verified first. Then `deploy.sh` renders the manifests with the image digests and commits them to the `env/staging` branch. It waits until Argo CD reports that commit as Synced and Healthy, checks the rollout, and runs a smoke test. **On any failure, it reverts the commit and waits for Argo CD to roll the cluster back.**
4. **Deploy to prod.** This waits for a reviewer to approve the `prod` environment, then runs the same steps through `env/prod`, plus a public HTTPS check.

Images are deployed **by digest**, never by tag. Every action is pinned to a commit SHA and
every scanner image to a digest. Dependabot opens weekly PRs to update them, and the npm
packages, base images and Terraform provider.

## GitOps with Argo CD

Argo CD runs inside the cluster and pulls changes from Git. Nothing outside the cluster
applies manifests.

- **Rendered manifests on environment branches.** `env/staging` and `env/prod` each hold one
  file, `manifests.yaml`: the Kustomize overlay rendered with the signed image digests. Each
  commit links to its source commit and pipeline run. `git log env/prod` is the deployment history,
  and the diff of each commit shows exactly what changed in the cluster.
- **Two Applications** (`elvi-staging`, `elvi-prod`) in the `elvi` AppProject:
  - **Automated sync:** a new commit is applied within about a minute.
  - **Prune:** objects deleted from Git are deleted from the cluster, after the rest has synced.
  - **Self-heal:** a manual `kubectl edit` is reverted.
  - **Replicas:** the API's replica count is ignored in the diff, so Argo CD doesn't fight the HorizontalPodAutoscaler.
- **The AppProject is the guard rail.** It allows only this repository as a source, only the
  two app namespaces as destinations, no cluster-scoped objects and only the 15 kinds the app
  uses. A bad manifest can't create a ClusterRole or touch another namespace.
- **Promotion is a Git commit.** Prod changes only when the approved `prod` job commits to
  `env/prod`. The images are the same ones staging tested.
- **Rollback is a Git commit too.** A failed deploy is reverted on the branch, and Argo CD
  syncs the revert. To roll back by hand, revert the last commit on `env/prod`.
- **Diffing** is server-side, so defaults added by the API server and by CRDs don't show as drift.

Argo CD is not exposed publicly, and its own pods have a default-deny ingress policy:

```bash
kubectl -n argocd port-forward svc/argocd-server 8443:443     # https://localhost:8443, user admin
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d
kubectl -n argocd get applications                            # sync and health at a glance
```

Change the admin password after the first sign-in, then delete `argocd-initial-admin-secret`.

## Security decisions

- **No long-lived cloud keys anywhere.** GitHub authenticates with OIDC through Workload Identity Federation. The trust condition pins the numeric repository and owner IDs.
- **Three CI identities, each with one job.**
  - `elvi-ci-pusher` can push images, and only from `refs/heads/main`.
  - `elvi-deploy-staging` and `elvi-deploy-prod` can each be assumed only by a job in the matching GitHub environment.
  - In Kubernetes, each deployer is **read-only** in its own namespace: it can watch the rollout, read logs and port-forward for the smoke test, and read its own Argo CD Application. It can't create, change or delete anything, read Secrets or change RBAC. Deploying means committing to Git, which Argo CD then applies.
- **Control plane.** CI reaches it through the DNS endpoint, which checks IAM on every request, so no runner IPs are allow-listed. The IP endpoint accepts only `master_authorized_cidrs` (empty by default).
- **Private nodes.**
  - All outbound traffic leaves through one NAT IP, the only entry on the Atlas allow-list.
  - Nodes use a minimal service account, not the Editor-level default one.
  - Shielded VMs; pods see the GKE metadata server, not node credentials.
- **Secrets.**
  - Values live only in Secret Manager, never in Git, images or Terraform state.
  - External Secrets syncs them through Workload Identity. Each environment's identity can read only that environment's two secrets.
  - Every read is audit-logged.
- **Pods.**
  - Pod Security Standards are enforced at `restricted` on the app namespaces.
  - Pods run as non-root UID 10001 with a read-only root filesystem and all Linux capabilities dropped.
  - Pods have no Kubernetes API token.
- **Network policies (enforced by Dataplane V2).**
  - Default deny.
  - DNS allowed.
  - Load balancer to the app on 8080.
  - Prometheus to the API on 9464.
  - The API and jobs may reach the internet on 443 and 27017, but not private ranges or the metadata server.
- **Edge.**
  - TLS 1.2+ (`MODERN` profile); HTTP redirects to HTTPS.
  - Cloud Armor:
    - Blocks known CVE probes such as Log4Shell.
    - Runs OWASP SQLi, XSS, LFI and RCE rules, starting in preview: set `waf_preview = false` once the logs show no false positives.
    - Throttles login to 10 attempts per minute per IP.
    - Applies a general per-IP rate limit.
- **Supply chain.** Base images pinned by digest; images scanned, signed and verified before deploy.

**Old credentials:** commits from before `.env` was git-ignored are public. Rotate the MongoDB
Atlas password and the JWT secret, and use only the new values in Secret Manager.

## Observability

- **Metrics.** The API exports RED metrics, with route labels taken from the route pattern (`/api/customers/:id`, not real IDs), Node.js runtime metrics, and `elvi_database_up`.
- **Prometheus.** The self-hosted kube-prometheus-stack keeps 7 days of data. It replaces Google Managed Prometheus, which bills per sample. A ServiceMonitor scrapes the API every 30 s.
- **SLOs.**
  - 99.5% of API requests succeed (non-5xx).
  - 95% complete within 300 ms.
- **Alerts** (`deploy/platform/monitoring/elvi-alerts.yaml`):
  - Multi-window burn-rate alerts on the error budget: **fast** (14.4× over 1 h and 5 min) and **slow** (6× over 6 h and 30 min).
  - Latency.
  - Target down.
  - Database down.
  - Crash loops.
  - Autoscaler at maximum.
  - Failed or missing CronJob runs.
  - An Argo CD application out of sync for 15 minutes, or unhealthy for 10.
- **Grafana.** The "ELVI overview" dashboard is loaded automatically. It shows SLO stats, error-budget burn, RED panels, saturation (CPU, memory, event-loop lag) and workloads.

```bash
kubectl -n monitoring port-forward svc/kube-prometheus-stack-grafana 3000:80
kubectl -n monitoring get secret kube-prometheus-stack-grafana -o jsonpath='{.data.admin-password}' | base64 -d
# Prometheus: svc/kube-prometheus-stack-prometheus 9090   Alertmanager: svc/kube-prometheus-stack-alertmanager 9093
```

Grafana and Prometheus are deliberately not exposed publicly. Alertmanager starts with a null
receiver, so alerts show in its UI. To be notified, add an email or Slack receiver in
`deploy/platform/values/kube-prometheus-stack.yaml`.

## First-time setup

Tools: `gcloud`, `terraform` ≥ 1.9, `kubectl`, `helm`, and `gke-gcloud-auth-plugin`.

**1. Project and state bucket**

```bash
gcloud billing accounts list
infra/gcp/bootstrap.sh <new-project-id> <billing-account-id>
```

**2. Infrastructure**

```bash
cd infra/gcp
cp terraform.tfvars.example terraform.tfvars   # set project_id and billing_account_id
terraform init -backend-config=backend.hcl
terraform apply
terraform output                               # used in the next steps
```

**3. MongoDB Atlas**

- Create a separate database user for each environment, for example `elvi_staging` and `elvi_prod`. Give each access to its own database only.
- Add `nat_egress_ip/32` to the IP access list, alongside the Render IPs that are already there for the current deployment.

**4. Secret values** (never typed into a file)

```bash
for env in staging prod; do
  read -rsp "MongoDB URI for $env: " v && printf '%s' "$v" | tr -d '[:cntrl:]' | gcloud secrets versions add "elvi-$env-mongo-uri" --data-file=- && echo
  # tr strips control characters: \r from Windows line endings, ^V if pasted with Ctrl+V
  openssl rand -base64 48 | tr -d '\r\n' | gcloud secrets versions add "elvi-$env-jwt-secret" --data-file=-
done
```

**5. Cluster platform**

```bash
gcloud container clusters get-credentials elvi-gke --location asia-south1-a --dns-endpoint
GCP_PROJECT_ID=<project-id> deploy/platform/install.sh
```

**6. GitHub.** Go to Settings > Secrets and variables > Actions > **Variables**. None of these values is secret.

| Repository variable | Value |
|---|---|
| `GCP_PROJECT_ID` | project ID |
| `GCP_REGION` | `asia-south1` |
| `GKE_CLUSTER` / `GKE_LOCATION` | `elvi-gke` / `asia-south1-a` |
| `GAR_REPOSITORY` | output `image_registry` |
| `GCP_WIF_PROVIDER` | output `wif_provider` |
| `GCP_PUSHER_SA` | output `ci_pusher_service_account` |

Then create the two environments under Settings > Environments:

- **`staging`:**
  - Deployment branches: `main` only.
  - Variable `GCP_DEPLOY_SA`: `elvi-deploy-staging@…`
- **`prod`:**
  - Required reviewers: you.
  - Deployment branches: `main` only.
  - Variables:
    - `GCP_DEPLOY_SA`: `elvi-deploy-prod@…`
    - `PROD_DOMAIN`: for example `gke.elvistudio.dpdns.org`

**7. DNS.** Create an `A` record from `PROD_DOMAIN` to `prod_ingress_ip`. The managed
certificate turns active within about an hour of the record resolving.

**8. Deploy.** Push to `main`, or re-run the workflow. Then check:
`kubectl -n elvi-prod get externalsecret,pods,ingress,managedcertificate`.

## Day to day

| Task | How |
|---|---|
| Roll back | Revert the last commit on `env/prod` (`git revert` and push, or in the GitHub UI) and Argo CD syncs it. Or open an earlier successful run and use "Re-run this job" on its deploy job: it commits that run's signed digests again. Don't use `kubectl rollout undo`, because self-heal puts Git's version back. |
| See what's deployed | `git log origin/env/prod`, or `kubectl -n argocd get applications` |
| Rotate a secret | `gcloud secrets versions add …`. External Secrets picks it up within an hour, or force a sync with `kubectl -n elvi-prod annotate externalsecret elvi-api-secrets force-sync=$(date +%s) --overwrite`. Then `kubectl -n elvi-prod rollout restart deployment/elvi-api`. |
| Run a job now | `kubectl -n elvi-prod create job --from=cronjob/elvi-mark-overdue manual-$(date +%s)` |
| Enforce the WAF | Set `waf_preview = false`, then `terraform apply` |
| Pause or resume | `infra/gcp/teardown.sh pause`; later `terraform apply` + `deploy/platform/install.sh` + re-run the pipeline |

Staging CronJobs are suspended, so staging never sends real reminder emails or SMS.

Manual `kubectl` changes to objects Argo CD manages (Deployments, Services, CronJobs and so on)
are reverted within a minute. Make lasting changes in `deploy/k8s/` and let the pipeline ship
them. One-off Jobs, restarts and secret syncs are fine, because Argo CD doesn't track them.

## Runbook

Start every investigation with:

```bash
kubectl -n elvi-prod get pods,deploy,hpa,cronjob,job
kubectl -n elvi-prod logs deploy/elvi-api --since=30m | grep -E '"level":(50|60)'
```

**ElviErrorBudgetFastBurn / SlowBurn.** More than the allowed share of API requests return 5xx.

- In Grafana, open "Error ratio (5xx) vs SLO budget" and "Requests per second by route" to find the failing route.
- If it started with a deploy, roll back first and investigate after.
- If `elvi_database_up` is 0, see ElviDatabaseDown.

**ElviHighLatency.** p95 is above 300 ms.

- Check the CPU and event-loop lag panels.
- If the HPA is at its maximum, see ElviApiAtMaxReplicas.
- If one route stands out in "Slowest routes (p95)", it's usually a slow MongoDB query: check Atlas Performance Advisor.

**ElviApiTargetDown / ElviProductionApiMissing.** Prometheus can't scrape the API, or no production API is up.

- Run `kubectl -n elvi-prod describe pod -l app.kubernetes.io/component=api`.
- Spot reclamation reschedules pods within minutes. A pod stuck in `Pending` means no capacity: check `kubectl get nodes` and the node pool's autoscaler events.

**ElviDatabaseDown.** The API can't reach MongoDB.

- `/readyz` fails, so pods leave the load balancer on purpose.
- Check the Atlas status page.
- Check that the NAT IP is still on the Atlas allow-list. It changes only after `teardown.sh destroy`.
- Check that the secret is synced: `kubectl -n elvi-prod get externalsecret`.

**ElviPodCrashLooping.**

- Run `kubectl -n elvi-prod logs <pod> --previous`.
- A startup error naming an env variable means config or secret: check the ExternalSecret status.

**ElviApiAtMaxReplicas.** The HPA can't add more pods.

- Raise `maxReplicas` in `deploy/k8s/base/api.yaml` or the node pool's `max_nodes`.
- Check the cost table first.

**ElviCronJobFailed / ElviOverdueJobNotRunning.**

- Run `kubectl -n elvi-prod logs job/<job-name>`. The jobs are idempotent, so after a fix, run one manually as shown under [Day to day](#day-to-day).
