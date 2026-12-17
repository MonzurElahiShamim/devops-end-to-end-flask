# DevOps Engineer Assessment Task

End-to-end production-ready web service (**Python / Flask**) with containerization, GitHub Actions CI/CD (with security gates and automatic EC2 rollback), AWS Terraform IaC, Kubernetes manifests, a full 6-component observability stack, and Linux automation scripting.

---

## Table of Contents

1. [Architecture Overview](#1-architecture-overview)
2. [Prerequisites & Quick Start (Local App + Observability)](#2-prerequisites--quick-start-local-app--observability)
3. [Running Tests, Health Script, Terraform & Kubernetes](#3-running-tests-health-script-terraform--kubernetes)
4. [Observability Deep Dive (Metrics, Logs, Alerts & Troubleshooting)](#4-observability-deep-dive)
5. [Design Decisions & Trade-offs](#5-design-decisions--trade-offs)
6. [Deployment & Rollback Strategy](#6-deployment--rollback-strategy)
7. [Security Considerations](#7-security-considerations)
8. [Rough Monthly AWS Cost Estimate (Production)](#8-rough-monthly-aws-cost-estimate-production)
9. [What I Would Improve With More Time](#9-what-i-would-improve-with-more-time)
10. [AI Tools Disclosure](#10-ai-tools-disclosure)

---

## 1. Architecture Overview

### CI/CD & AWS EC2 Deployment Flow

```mermaid
flowchart LR
    Dev[Developer Push / PR] --> PR{GitHub Actions CI<br/>Pull Request}
    PR -->|Ruff + Pytest + Coverage| Lint[Lint & Unit Tests]
    PR -->|Hadolint + ShellCheck| Static[Dockerfile & Shell Lint]
    Lint --> Scan[Docker Build + Trivy<br/>Fail on CRITICAL]
    Static --> Scan

    Dev -->|Merge to main| CD[GitHub Actions CD]
    CD -->|QEMU + Buildx + GHA Cache| MultiArch[Build linux/amd64 + linux/arm64<br/>Tag: sha + semver]
    MultiArch --> GHCR[(GitHub Container Registry<br/>ghcr.io)]
    CD -->|GitHub OIDC<br/>No Static Keys| SSM[AWS Systems Manager<br/>SendCommand]
    SSM --> EC2[AWS EC2 Instance<br/>Docker + Smoke Test /health]
    GHCR -->|docker pull| EC2
    EC2 -->|Failure| Rollback[Auto-Rollback to<br/>Previous Container]
    EC2 -->|awslogs driver| CW[Amazon CloudWatch Logs]
```

### Kubernetes & Local Observability Flow

```mermaid
flowchart TB
    subgraph K8s["Local Kubernetes Cluster (kind / minikube / k3d)"]
        Ing[Ingress / port-forward] --> Svc[Service: ClusterIP :80]
        Svc --> Pod1[Pod 1 :8080<br/>non-root, read-only FS]
        Svc --> Pod2[Pod 2 :8080<br/>non-root, read-only FS]
        CM[ConfigMap] --> Pod1
        CM --> Pod2
        Sec[Secret] --> Pod1
        Sec --> Pod2
        HPA[HPA: 2-6 replicas<br/>CPU 70%] -.-> Pod1
    end

    subgraph Obs["Observability Stack (Internal Docker Network)"]
        App[Flask App :8080<br/>/metrics + JSON stdout]
        NE[Node Exporter :9100]
        CA[cAdvisor :8080]
        Prom[Prometheus<br/>15d retention + Alert Rules]
        Alloy[Grafana Alloy<br/>Docker SD + JSON Parser]
        Loki[Loki<br/>7d retention]
        Graf[Grafana :3000<br/>ONLY host-exposed UI]

        Prom -->|scrapes| App
        Prom -->|scrapes| NE
        Prom -->|scrapes| CA
        App -->|Docker logs| Alloy
        Alloy -->|pushes| Loki
        Graf -->|PromQL| Prom
        Graf -->|LogQL| Loki
    end
```

---

## 2. Prerequisites & Quick Start (Local App + Observability)

### Prerequisites
- **Docker** & **Docker Compose v2** (`docker compose version`)
- **Python 3.12+** (only needed to run unit tests outside Docker)
- **Terraform >= 1.6** & **AWS CLI v2** (for Step 3 AWS provisioning)
- **kubectl** + **kind / minikube / k3d** (for Step 4 Kubernetes deployment)
- **Bash 4+ / Linux** (for Step 6 `system_health.sh`)

### Step-by-Step Local Run

1. **Configure environment variables** (never commit `.env`):
   ```bash
   cp .env.example .env
   # Edit .env and set a strong GF_SECURITY_ADMIN_PASSWORD
   ```

2. **Run the web service alone** (exposed on `http://localhost:8080`):
   ```bash
   docker compose up -d --build
   ```

3. **Run the web service + full 6-component observability stack**:
   ```bash
   docker compose -f docker-compose.yml -f docker-compose.monitoring.yml up -d --build
   ```

4. **Verify endpoints**:
   ```bash
   curl http://localhost:8080/
   # {"message":"Hello from DevOps Task!","status":"running","version":"1.0.0"}

   curl http://localhost:8080/health
   # {"environment":"local","status":"healthy","version":"1.0.0"}

   curl http://localhost:8080/metrics | head -n 20
   ```

5. **Access Grafana & Dashboards**:
   - Open **http://localhost:3000** in your browser.
   - Sign in using `GF_SECURITY_ADMIN_USER` and `GF_SECURITY_ADMIN_PASSWORD` from your `.env` file.
   - Navigate to **Dashboards → DevOps Assessment** to open the 3 auto-provisioned dashboards:
     1. **Application Overview & Logs** (request rate, error rate, p50/p95/p99 latency + live Loki logs panel)
     2. **Host System Metrics (Node Exporter)** (CPU, memory, disk, network)
     3. **Container Resource Metrics (cAdvisor)** (per-container CPU, memory working set, memory % of limit)

6. **Final Docker Image Size**:
   - Base: `python:3.12.15-alpine3.23` multi-stage build (virtual environment copied cleanly from builder stage).
   - Measured final image size: **102 MB** unpacked disk usage (**24.3 MB** compressed content size) via `docker images devops-task-app`.

---

## 3. Running Tests, Health Script, Terraform & Kubernetes

### A. Unit Tests & Linting
```bash
python -m venv .venv
source .venv/bin/activate
pip install -r app/requirements.txt -r app/requirements-dev.txt

ruff check app tests
pytest --cov=app --cov-report=term-missing
```

### B. CI/CD Secrets & Variables Configuration (GitHub Actions)
Configure the following in **GitHub Repository → Settings → Secrets and variables → Actions**:

| Type | Name | Description |
| :--- | :--- | :--- |
| **Secret** | `AWS_ROLE_ARN` | IAM Role ARN created by `terraform/oidc.tf` for keyless GitHub OIDC auth |
| **Variable** | `EC2_INSTANCE_ID` | EC2 Instance ID from `terraform output instance_id` |
| **Variable** | `AWS_REGION` | AWS region (default: `us-east-1`) |
| **Variable** | `CLOUDWATCH_LOG_GROUP` | Log group name (default: `/devops-task/production/app`) |
| **Variable** | `APP_ENVIRONMENT` | Environment name passed to container (default: `production`) |

> `GITHUB_TOKEN` is automatically provided by GitHub Actions for pushing to GHCR (`ghcr.io`). No static AWS keys or Docker Hub tokens are stored anywhere.

### C. Terraform Infrastructure (AWS)

1. **Bootstrap Remote State (S3 + DynamoDB Lock Table)** *(one-time)*:
   ```bash
   cd terraform/bootstrap
   terraform init
   terraform apply -var="state_bucket_name=<your-unique-tf-state-bucket>"
   ```

2. **Initialize & Provision Staging or Production**:
   ```bash
   cd terraform
   cp envs/backend.hcl.example envs/backend-production.hcl
   # Update bucket name in envs/backend-production.hcl and image/repo in envs/production.tfvars

   terraform init -backend-config=envs/backend-production.hcl
   terraform plan -var-file=envs/production.tfvars -out=tfplan
   terraform apply tfplan
   ```

3. **Tear Down Resources After Testing**:
   ```bash
   terraform destroy -var-file=envs/production.tfvars
   ```

### D. Kubernetes Deployment (Local: `kind` / `minikube` / `k3d`)

1. **Build & load the image into your local cluster**:
   ```bash
   docker build -t devops-task-app:1.0.0 .
   # For kind:
   kind load docker-image devops-task-app:1.0.0
   # For minikube:
   # minikube image load devops-task-app:1.0.0
   ```

2. **Create the Secret imperatively (never committed in plain text)**:
   ```bash
   kubectl apply -f k8s/namespace.yaml
   kubectl -n devops-task create secret generic devops-task-secret \
     --from-literal=API_KEY="local-dev-secret-value"
   ```

3. **Apply all manifests via Kustomize**:
   ```bash
   kubectl apply -k k8s/
   kubectl -n devops-task get pods,svc,ingress,hpa
   ```

4. **Access the Service** (via Ingress or `port-forward` alternative):
   ```bash
   kubectl -n devops-task port-forward svc/devops-task-app 8080:80
   curl http://localhost:8080/
   ```

5. **Zero-Downtime Rolling Update & Rollback Demonstration**:
   ```bash
   # Trigger zero-downtime rolling update (maxUnavailable: 0, maxSurge: 1)
   kubectl -n devops-task set image deployment/devops-task-app app=ghcr.io/monzurelahishamim/devops-end-to-end-flask:sha-<commit_sha>
   kubectl -n devops-task rollout status deployment/devops-task-app

   # Inspect rollout history and roll back to previous revision
   kubectl -n devops-task rollout history deployment/devops-task-app
   kubectl -n devops-task rollout undo deployment/devops-task-app
   kubectl -n devops-task rollout status deployment/devops-task-app
   ```

   **Verified Output (`kind` cluster):**
   ```text
   $ kubectl -n devops-task get pods,svc,ingress,hpa
   NAME                                  READY   STATUS    RESTARTS   AGE
   pod/devops-task-app-6595899f8-9ch9c   1/1     Running   0          36s
   pod/devops-task-app-6595899f8-kfhxl   1/1     Running   0          36s

   NAME                      TYPE        CLUSTER-IP    EXTERNAL-IP   PORT(S)   AGE
   service/devops-task-app   ClusterIP   10.96.88.97   <none>        80/TCP    39s

   NAME                                        CLASS   HOSTS               ADDRESS   PORTS   AGE
   ingress.networking.k8s.io/devops-task-app   nginx   devops-task.local             80      39s

   NAME                                                      REFERENCE                    TARGETS              MINPODS   MAXPODS   REPLICAS   AGE
   horizontalpodautoscaler.autoscaling/devops-task-app-hpa   Deployment/devops-task-app   cpu: <unknown>/70%   2         6         2          39s

   $ kubectl -n devops-task set image deployment/devops-task-app app=ghcr.io/monzurelahishamim/devops-end-to-end-flask:sha-<commit_sha>
   deployment.apps/devops-task-app image updated
   Waiting for deployment "devops-task-app" rollout to finish: 1 out of 2 new replicas have been updated...
   Waiting for deployment "devops-task-app" rollout to finish: 1 old replicas are pending termination...
   deployment "devops-task-app" successfully rolled out

   $ kubectl -n devops-task rollout undo deployment/devops-task-app
   deployment.apps/devops-task-app rolled back
   Waiting for deployment "devops-task-app" rollout to finish: 1 out of 2 new replicas have been updated...
   Waiting for deployment "devops-task-app" rollout to finish: 1 old replicas are pending termination...
   deployment "devops-task-app" successfully rolled out

   $ kubectl -n devops-task get pods
   NAME                              READY   STATUS        RESTARTS   AGE
   devops-task-app-6595899f8-q9zm8   1/1     Running       0          16s
   devops-task-app-6595899f8-xmtq4   1/1     Running       0          10s
   devops-task-app-6f46998b6-vvgbb   1/1     Terminating   0          37s
   ```

6. **Adapting This Setup for Production on Amazon EKS**:
   - **Ingress Controller:** Replace local NGINX ingress with **AWS Load Balancer Controller** provisioning an internet-facing ALB with ACM TLS certificates (HTTPS termination + HTTP→HTTPS redirect) and WAF.
   - **Secrets Management:** Replace imperative `kubectl create secret` with **External Secrets Operator (ESO)** syncing from **AWS Secrets Manager** (or AWS KMS-encrypted Sealed Secrets for GitOps).
   - **Node Autoscaling:** Pair the pod-level `HPA` with **Karpenter** (or Cluster Autoscaler) + a `PodDisruptionBudget` (`minAvailable: 1`) and topology spread constraints across ≥2 Availability Zones.
   - **IAM Roles for Service Accounts (IRSA / EKS Pod Identity):** Attach a dedicated Kubernetes `ServiceAccount` bound to a least-privilege IAM role instead of node-level instance profiles.

### E. Linux Automation Script (`system_health.sh`)

```bash
chmod +x scripts/system_health.sh

# Human-readable output (appends to health_log.txt)
./scripts/system_health.sh --cpu 80 --mem 85 --disk 80

# JSON output
./scripts/system_health.sh --json --cpu 80 --mem 85 --disk 80

# Show help
./scripts/system_health.sh --help
```

**Install as a `systemd` timer (every 5 minutes)**:
```bash
sudo cp scripts/system_health.sh /usr/local/bin/system_health.sh
sudo chmod +x /usr/local/bin/system_health.sh
sudo cp scripts/systemd/system-health.service /etc/systemd/system/
sudo cp scripts/systemd/system-health.timer /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now system-health.timer
systemctl list-timers system-health.timer
```
*(Alternatively, copy `scripts/cron/system-health.cron` to `/etc/cron.d/system-health`.)*

---

## 4. Observability Deep Dive

### Alerting Rules & Threshold Reasoning (`observability/prometheus/alerts.yml`)

| Alert | Threshold | `for` Duration | Reasoning |
| :--- | :--- | :--- | :--- |
| `AppInstanceDown` | `up{job="devops-app"} == 0` | `1m` | 1m covers 4 missed 15s scrapes—fast enough to catch real outages while ignoring brief container restarts. |
| `HighHttpErrorRate` | Error ratio `> 5%` (with traffic `> 0.1 rps`) | `2m` | Prevents paging on a single stray 404/500 during low traffic while catching sustained regressions quickly. |
| `HighHttpLatencyP95` | `p95 > 500ms` | `5m` | Lightweight HTTP endpoints should respond in <50ms; sustained >500ms over 5m indicates saturation or downstream stalls. |
| `HostDiskUsageHigh` | Disk `> 80%` | `5m` | Leaves a 20% buffer for log growth and OS operations before disk-full crashes occur; 5m avoids transient build spikes. |
| `ContainerMemoryNearLimit` | Working set `> 85%` of limit | `3m` | Provides early warning before Linux OOMKiller terminates the container, filtering out brief GC/startup peaks. |

### Loki Label Cardinality Choices (`observability/alloy/config.alloy`)
- **Indexed Labels (`stage.labels`):** Only low-cardinality fields (`container_name`, `compose_service`, `service`, `environment`, `level`) are promoted to Loki stream labels. Each has a small, bounded set of values (e.g., 4–5 log levels), keeping Loki's index compact and queries fast.
- **Structured Metadata (`stage.structured_metadata`):** Higher-cardinality fields (`path`, `method`, `status`) are stored as structured metadata rather than stream labels. URL paths can be unbounded (e.g., arbitrary 404 probes), which would cause index explosion if made into labels—yet structured metadata still allows fast LogQL filtering like `{service="devops-task-app"} | path="/bad-route"`.

### Host Mounts & Privileges for cAdvisor & Node Exporter
- **Node Exporter:** Mounts `/proc:/host/proc:ro`, `/sys:/host/sys:ro`, and `/:/rootfs:ro` strictly **read-only** so it can read kernel CPU/memory/network counters and host filesystem usage without being able to modify host files.
- **cAdvisor:** Mounts `/:/rootfs:ro`, `/var/run:/var/run:ro`, `/sys:/sys:ro`, `/var/lib/docker:/var/lib/docker:ro` (read-only) plus `/dev/kmsg` to inspect Linux cgroup hierarchies and container memory/CPU limits. Neither container is exposed to the host network—only Prometheus scrapes them over the internal Docker bridge network.

### Troubleshooting Walkthrough: *"An error spike appears on the Application dashboard. How do you find the cause using these tools?"*

1. **Scope the spike on the Application Overview dashboard:** Highlight the exact time window of the spike on the **HTTP Error Rate** panel. Check the legend (`{{endpoint}} ({{status}})`) to see immediately whether the errors are client errors (`4xx`, e.g., bad routes/clients) or server errors (`5xx`) and which endpoint is affected.
2. **Correlate with live logs in the same view:** Because the **Application Structured Logs (Loki)** panel sits directly alongside the metrics and shares the dashboard time range, inspect the logs from that exact window. Filter in Grafana Explore using `{service="devops-task-app", level=~"ERROR|WARNING"} | json` (and optionally `| status >= 500` or `| path="..."`) to see the exact failing requests, stack traces (`exception` field), and `remote_addr`.
3. **Check Latency & Container Health:** Look at the **p50/p95/p99 Latency** panel to see if errors correlate with timeouts, then switch to the **Container Resource Metrics (cAdvisor)** dashboard to verify whether the `devops-task-app` container hit CPU throttling or approached its 256 MB memory limit (OOM restarts).
4. **Rule out Host Exhaustion:** Finally, check the **Host System Metrics (Node Exporter)** dashboard for host disk full (>80%), CPU steal/saturation, or network packet drops.

### Evidence & Screenshots

#### Pull Request CI Checks (Ruff, Pytest + Coverage, Hadolint, ShellCheck, Trivy 0 CRITICAL CVEs)
![PR CI Checks Passing](docs/screenshots/ci-pr-checks.jpg)

#### CD Pipeline: Multi-Arch GHCR Push & Live AWS SSM EC2 Deploy (Keyless GitHub OIDC)
![CD Pipeline Deployment Success](docs/screenshots/cd-deploy-success.jpg)

#### Grafana — Application Overview & Correlated Loki Structured Logs
![Grafana Application Dashboard](docs/screenshots/grafana-application.jpg)

#### Grafana — Host System Metrics (Node Exporter)
![Grafana Host Dashboard](docs/screenshots/grafana-host.jpg)

#### Grafana — Container Resource Metrics (cAdvisor)
*(Note: Dashboard was captured in GitHub Codespaces' nested Docker-in-Docker sandbox, which isolates individual container cgroup names from cAdvisor; on a standard Linux host/VM or Docker Desktop, per-container CPU, memory working set, and % of configured memory limit populate automatically from `container_memory_working_set_bytes{name!=""}`.)*
![Grafana Containers Dashboard](docs/screenshots/grafana-containers.png)

#### Live Verification Logs (`terraform apply` + EC2 + `system_health.sh`)
```text
# Live AWS EC2 provisioned via Terraform (resources destroyed after testing)
$ curl -s $(terraform output -raw app_url)
{"message":"Hello from DevOps Task!","status":"running","version":"1.0.0"}

$ curl -s $(terraform output -raw health_url)
{"environment":"production","status":"healthy","version":"1.0.0"}

# Linux health automation script (human-readable + JSON)
$ ./scripts/system_health.sh --cpu 80 --mem 85 --disk 80
=== System Health Report [2026-12-17T17:42:56Z] (codespaces-2e79de) ===
Status      : HEALTHY (exit=0)
CPU Usage   : 35.1% (warn=80%, crit=95%)
Memory Usage: 28.7% (warn=85%, crit=95%)
Load Average: 0.91 1.18 1.45
```

---

## 5. Design Decisions & Trade-offs

- **Alpine (`python:3.12.15-alpine3.23`) vs. Distroless:** Chose pinned Alpine with a multi-stage virtualenv build over Distroless because Python's `urllib.request`-based `HEALTHCHECK` and `exec gunicorn` startup with dynamic `${PORT}` work cleanly with minimal overhead (~68 MB) while keeping zero compilers or `pip` caches in the runtime stage. Distroless removes `/bin/sh` for an even smaller attack surface, which would be a great next step once static config or a Go binary is used.
- **Gunicorn 1 Worker / 4 Threads for Prometheus Metrics:** Prometheus `prometheus_client` keeps counters/histograms in process memory. Running 1 worker with 4 threads (`--workers 1 --threads 4`) avoids split/inconsistent metrics across multiple Gunicorn worker processes without introducing `PROMETHEUS_MULTIPROC_DIR` shared-file complexity.
- **EC2 vs. ECS vs. EKS:** Used EC2 for Step 3 as requested (Free Tier friendly, transparent Docker + CloudWatch Logs + SSM lifecycle). In real production, **ECS Fargate** (for simpler teams) or **EKS** (for multi-service Kubernetes orgs) eliminates host OS patching and manual container orchestration.
- **GHCR + GitHub OIDC + SSM vs. Long-Lived Keys + SSH:** Pushing to GHCR uses ephemeral `GITHUB_TOKEN`, and deploying to EC2 uses GitHub OIDC (`sts:AssumeRoleWithWebIdentity`) + AWS SSM (`SendCommand`). Zero static AWS keys exist in GitHub Secrets and port 22 (SSH) is completely closed on the EC2 Security Group.
- **Image Tagging Strategy:** Every `main` build publishes both an immutable commit tag (`sha-<short_sha>`) and a semantic version tag (`<VERSION>`). Deployments pin to `sha-<short_sha>` so every rollout is deterministic and auditable—never relying on mutable `:latest`.

---

## 6. Deployment & Rollback Strategy

- **EC2 (CI/CD):** On push to `main`, GitHub Actions builds and pushes the multi-arch image, then invokes an SSM script on EC2 that:
  1. Renames the currently healthy container to `devops-task-app-previous`.
  2. Starts the new image and polls `http://127.0.0.1:8080/health` up to 10 times (20s window).
  3. **On success:** Deletes the backup container.
  4. **On failure:** Prints failure logs, removes the broken container, renames and restarts `devops-task-app-previous`, verifies it is healthy, and fails the GitHub Actions job.
- **Kubernetes:** Uses `RollingUpdate` with `maxUnavailable: 0` and `maxSurge: 1` combined with `readinessProbe` on `/health` and `terminationGracePeriodSeconds: 30` (paired with Gunicorn `--graceful-timeout 30`). New pods must pass readiness before old pods receive `SIGTERM`. Rolling back is a single atomic command: `kubectl -n devops-task rollout undo deployment/devops-task-app`.

---

## 7. Security Considerations

- **Secrets Management:** Zero hardcoded secrets in Git. `.env`, `*.pem`, `k8s/secret.yaml`, and Terraform state files are `.gitignore`d. AWS auth uses short-lived OIDC tokens; Grafana credentials are injected via `.env` with required variable syntax (`:?`).
- **Supply Chain & Image Scanning:** Base images and monitoring images are version-pinned. Pull Requests run **Hadolint**, **ShellCheck**, and **Trivy** (failing the build on any `CRITICAL` CVE).
- **Least-Privilege IAM:** The EC2 Instance Profile only grants `AmazonSSMManagedInstanceCore` and `logs:CreateLogStream`/`PutLogEvents` scoped strictly to its own CloudWatch Log Group ARN. The GitHub OIDC deploy role is scoped strictly to this repository and `ssm:SendCommand` on the single target EC2 instance ARN.
- **Network Exposure & Container Hardening:** EC2 exposes only port `8080` (no SSH port 22) and enforces **IMDSv2** + encrypted EBS. Containers run as non-root (`UID 10001`), with `readOnlyRootFilesystem: true`, `no-new-privileges`, dropped Linux capabilities (`ALL`), and bounded CPU/memory limits. In the observability stack, **only Grafana** is exposed to the host.

---

## 8. Rough Monthly AWS Cost Estimate (Production)

Estimated monthly cost in `us-east-1` for a small production setup (outside Free Tier):

| Resource | Specification | Est. Monthly Cost (USD) |
| :--- | :--- | :--- |
| **EC2 Instance** | 1× `t3.small` (2 vCPU, 2 GB RAM, On-Demand 730h) | ~$15.18 |
| **EBS Storage** | 20 GB `gp3` encrypted root volume | ~$1.60 |
| **Application Load Balancer** *(recommended for prod HTTPS)* | 1× ALB + minimal LCU usage | ~$18.00 |
| **CloudWatch Logs** | ~5 GB ingestion + 30-day retention | ~$2.65 |
| **S3 + DynamoDB** | Terraform remote state (<10 MB, pay-per-request locks) | <$0.10 |
| **Data Transfer Out** | ~20 GB/month internet egress | ~$1.80 |
| **Total (Single-EC2 + ALB)** | | **~$39 / month** |

*(For dev/assessment testing on Free Tier `t3.micro` without ALB, cost is **\$0/month**.)*

---

## 9. What I Would Improve With More Time

1. **TLS & Reverse Proxy / ALB:** Put an AWS Application Load Balancer (with ACM TLS certificate) or Caddy/NGINX reverse proxy in front of the EC2 container so traffic is HTTPS-only.
2. **Blue/Green Zero-Downtime on EC2:** Run the new container on an alternate local port and atomically flip an NGINX upstream before stopping the old container, eliminating the ~2-second cutover window during single-host EC2 redeploys.
3. **Supply Chain Signing & SBOM:** Add `Cosign` keyless image signing (via GitHub OIDC) and CycloneDX/SPDX SBOM generation in `cd.yml`.
4. **Alertmanager + Slack/Discord Routing:** Wire Prometheus Alertmanager to route `critical` and `warning` alerts to Slack/Discord with deduplication and inhibition rules.
5. **OpenTelemetry + Grafana Tempo:** Instrument Flask with OpenTelemetry auto-instrumentation to correlate distributed traces with Prometheus exemplars and Loki logs.
6. **Helm Chart & Multi-Environment K8s:** Package `k8s/` into a Helm chart with `values-staging.yaml` and `values-production.yaml`, plus `NetworkPolicy` and `PodDisruptionBudget`.

---

## 10. AI Tools Disclosure

An AI coding assistant was used as a pair-programming accelerator to scaffold boilerplate configurations (Flask endpoints, Prometheus/Loki/Alloy configs, Grafana dashboard JSONs, Terraform HCL, Kubernetes manifests, and documentation structure). Every component, security control, alert threshold, and architectural trade-off has been reviewed so I can explain and modify every part of the submission.
