# SOVEREIGN-AI — Finalized AWS + Kubernetes (`k3s`) + DevSecOps + FinOps Architecture

This directory provisions the **cost-optimized, security-hardened AWS infrastructure** for **SOVEREIGN-AI** without paying the Amazon EKS control-plane fee.

Instead of EKS, it deploys **CNCF-certified Kubernetes (`k3s`)** on **AWS Graviton (ARM64)** compute inside a **zero-egress VPC**, giving you real Kubernetes (`kubectl`, `NetworkPolicy`, Pod Security Standards, Kubernetes Jobs replacing `docker.sock`, Helm/ArgoCD), **DevSecOps** guardrails, and **FinOps** scale-to-zero controls.

---

## 1. Finalized Architecture Diagram

```text
                                 [ User / Browser ]
                                         │
                                   HTTPS (TLS 1.3)
                                         ▼
              ┌──────────────────────────────────────────────────────┐
              │ Edge Layer (Toggleable via `enable_alb_waf`)         │
              │  • Full AWS Mode: AWS WAFv2 + ALB + ACM TLS          │
              │  • FinOps Mode:   k3s Traefik/Caddy on App Edge      │
              └──────────────────────────┬───────────────────────────┘
                                         │
┌────────────────────────────────────────┼────────────────────────────────────────┐
│ Amazon VPC (10.20.0.0/16) — Multi-AZ   ▼                                        │
│                                                                                 │
│  ┌─ Public Subnets (10.20.0.0/24, 10.20.1.0/24) ─────────────────────────────┐  │
│  │  Internet Gateway  │  Optional ALB + WAF  │  Optional NAT (`enable_nat`)  │  │
│  └─────────────────────────────────────┬─────────────────────────────────────┘  │
│                                        │                                        │
│  ┌─ Private App Subnets (10.20.10.0/24, 10.20.11.0/24) ──────────────────────┐  │
│  │  k3s App Node (Graviton ARM64 `t4g.medium`, IMDSv2 hop=2, SSM-only)       │  │
│  │   ├── frontend      (Next.js :3000)                                       │  │
│  │   ├── api-ingress   (FastAPI gateway :8000, readOnlyFS, drop ALL)         │  │
│  │   ├── api-worker    (FastAPI + task loop, APP_EGRESS_ENFORCED=true)       │  │
│  │   ├── ollama-gateway(allowlisted /api/tags, /api/chat, /api/embed)        │  │
│  │   ├── sandbox-runner(RBAC Job launcher — NO docker.sock!)                 │  │
│  │   └── Sandbox Jobs  (uid 65532, NetworkPolicy DENY ALL, readOnlyFS)       │  │
│  └──────────────────────────┬─────────────────────────────┬──────────────────┘  │
│                             │                             │                     │
│  ┌─ Private AI Subnets (Scale-to-Zero ASG: `ai_node_desired_capacity = 0`) ──┐  │
│  │  k3s AI Worker (Spot/On-Demand `c7g`/`g5g` + EBS `gp3` model cache)       │  │
│  │   └── Ollama (:11434) — qwen3:1.7b, qwen2.5-coder:1.5b, nomic-embed, gemma│  │
│  └────────────────────────────────────────────────────────┼──────────────────┘  │
│                                                           │                     │
│  ┌─ Isolated Data Subnets (10.20.30.0/24, 10.20.31.0/24 — NO IGW/NAT Route) ─┐  │
│  │  • Amazon EFS (KMS-encrypted, RWX PVC for DATA_ROOT=/app/data)            │  │
│  │  • PostgreSQL 16 (RDS `db.t4g.micro` if `enable_rds=true`, else K8s EBS)  │  │
│  │  • Qdrant v1.15.4 (K8s StatefulSet on encrypted EBS `gp3`)                │  │
│  └───────────────────────────────────────────────────────────────────────────┘  │
│                                                                                 │
│  ┌─ Private AWS Backbone & Governance ───────────────────────────────────────┐  │
│  │  VPC Endpoints (S3 Gateway + optional ECR/Secrets/SSM/Logs Interface)     │  │
│  │  Amazon ECR (immutable tags, scan-on-push, lifecycle cleanup)             │  │
│  │  AWS KMS (CMK rotation) + Secrets Manager + GitHub OIDC Deploy Role       │  │
│  │  AWS Budgets (us-east-1: 80% ACTUAL + 100% FORECASTED) + Anomaly Monitor  │  │
│  └───────────────────────────────────────────────────────────────────────────┘  │
└─────────────────────────────────────────────────────────────────────────────────┘
```

---

## 2. Two Operating Modes (FinOps Toggle)

| Feature | `finops-dev` (Default in `variables.tf`) | `modern-aws-prod` |
|---|---|---|
| Kubernetes Control Plane | `k3s` on EC2 (**$0 control-plane fee**) | `k3s` on EC2 (**$0 control-plane fee**) |
| Edge / Ingress | In-cluster Traefik/Caddy (`enable_alb_waf = false`) | AWS WAFv2 + ALB (`enable_alb_waf = true`) |
| PostgreSQL | In-cluster StatefulSet on encrypted EBS (`enable_rds = false`) | Amazon RDS PostgreSQL 16 (`enable_rds = true`) |
| NAT Gateway | Disabled (`enable_nat_gateway = false`) | Optional (`enable_nat_gateway = true` only if outbound package pulls are required during bootstrap) |
| AI Inference Node | ASG `desired_capacity = 0` (scales up on demand) | ASG `desired_capacity = 1` (Spot ARM64 / GPU) |
| Shared File Storage | Amazon EFS (`DATA_ROOT=/app/data`) | Amazon EFS (`DATA_ROOT=/app/data`) |
| Security & FinOps | KMS, ECR, Secrets Manager, IMDSv2, SSM-only, Budgets | Same + WAFv2 + VPC Interface Endpoints |

---

## 3. DevSecOps Controls Built Into This Terraform

1. **Zero SSH Port 22:** No SSH ingress rules and no EC2 key pairs required. Access uses **AWS Systems Manager Session Manager** (`AmazonSSMManagedInstanceCore`) audited in CloudTrail.
2. **IMDSv2 Enforced for Containers:** `http_tokens = "required"` and `http_put_response_hop_limit = 2` so containers inside pods work securely without SSRF credential leaks.
3. **KMS Encryption Everywhere:** Customer-managed KMS key with automatic annual rotation encrypting EBS volumes, EFS, ECR repositories, Secrets Manager secrets, CloudWatch Logs, and optional RDS.
4. **Immutable Container Registry:** ECR repos use `image_tag_mutability = "IMMUTABLE"`, `scan_on_push = true`, and lifecycle expiration to prevent stale/vulnerable images from piling up.
5. **No Long-Lived CI Keys:** Optional GitHub Actions OIDC Identity Provider + scoped role (least privilege to push to ECR only).
6. **T4g Credit Billing Protection:** Explicitly sets `credit_specification { cpu_credits = "standard" }` so burstable instances never silently incur unlimited surplus CPU charges.

---

## 4. Quick Usage (Validate, Scan, Deploy, Destroy)

```bash
cd /Users/bulbuldas/SOVEREIGN-AI/infra/terraform
cp terraform.tfvars.example terraform.tfvars

terraform init
terraform fmt -check -recursive
terraform validate

# DevSecOps static scans
trivy config .
checkov -d .

# Preview & deploy (when ready with AWS credentials)
terraform plan -out=tfplan
terraform apply tfplan

# FinOps cleanup when finished testing
terraform destroy
```

---

## 5. DevSecOps CI/CD Pipelines (`.github/workflows/`)

Two workflows implement **separation of duties** and **FinOps lifecycle control**:

1. **[`.github/workflows/devsecops-ci.yml`](../../.github/workflows/devsecops-ci.yml)** (runs on every PR & push to `main`):
   - `app-quality-gate`: runs `npm run check` (`ruff`, `mypy`, `pytest`, `eslint`, `tsc`, `vitest`) and `npm run build`.
   - `sast-and-secrets`: runs **Gitleaks** secret detection and **Trivy** filesystem SCA/secret scan.
   - `terraform-iac-security`: runs `terraform fmt -check`, `terraform validate`, **Trivy** config scan, and **Checkov** policy check.
   - `container-build-scan-sign`: builds ARM64 Graviton images for `frontend`, `backend`, `sandbox-runner`, and `sandbox-runtime`, scans with **Trivy**, generates **SPDX SBOMs** with Syft, and on `main` (when `AWS_CI_ROLE_ARN` is set) pushes immutable tags to **Amazon ECR** via **OIDC** and signs digests with **Cosign**.
2. **[`.github/workflows/terraform-cd.yml`](../../.github/workflows/terraform-cd.yml)** (manual `workflow_dispatch` with GitHub Environment approval):
   - Supports `plan`, `apply`, and **`destroy`** (FinOps kill-switch to tear down AWS resources after demos).
   - Uses a separate `AWS_TERRAFORM_ROLE_ARN` secret so app build pipelines never hold infrastructure-admin permissions.
   - *Note:* Before running Terraform CD from GitHub Actions runners, configure an S3 remote backend in `versions.tf` so state persists across ephemeral CI runs.

### GitHub Secrets & Variables Needed for Live AWS Publishing
- **Variables:** `AWS_REGION` (e.g. `ap-south-1`), `ECR_REPO_PREFIX` (e.g. `sovereign-ai-dev`)
- **Secrets:**
  - `AWS_CI_ROLE_ARN`: output `github_ci_role_arn` from Terraform (ECR-only OIDC role)
  - `AWS_TERRAFORM_ROLE_ARN`: separate OIDC role for Terraform `plan`/`apply`/`destroy`

