variable "project_name" {
  type        = string
  default     = "sovereign-ai"
  description = "Project identifier used in resource names and FinOps tags"
}

variable "environment" {
  type        = string
  default     = "dev"
  description = "Environment name (dev, staging, prod)"
}

variable "aws_region" {
  type        = string
  default     = "ap-south-1"
  description = "Target AWS deployment region"
}

variable "vpc_cidr" {
  type        = string
  default     = "10.20.0.0/16"
  description = "VPC CIDR block"
}

# FinOps & Architecture Toggles (default = low-cost learning / dev mode)
variable "enable_nat_gateway" {
  type        = bool
  default     = false
  description = "FinOps toggle: enable single NAT Gateway (false saves hourly NAT fees)"
}

variable "enable_vpc_endpoints" {
  type        = bool
  default     = false
  description = "Enable AWS PrivateLink interface endpoints (ECR, Secrets Manager, SSM, Logs)"
}

variable "enable_rds" {
  type        = bool
  default     = false
  description = "Use managed Amazon RDS PostgreSQL (false uses in-cluster Postgres StatefulSet)"
}

variable "enable_alb_waf" {
  type        = bool
  default     = false
  description = "Enable public ALB + AWS WAFv2 edge (false uses in-cluster edge ingress)"
}

variable "acm_certificate_arn" {
  type        = string
  default     = ""
  description = "ACM TLS certificate ARN for ALB HTTPS listener when enable_alb_waf = true"
}

variable "allowed_ingress_cidrs" {
  type        = list(string)
  default     = ["0.0.0.0/0"]
  description = "Allowed client CIDRs for ALB HTTPS ingress"
}

# Compute sizing (Graviton ARM64)
variable "app_instance_type" {
  type        = string
  default     = "t4g.medium"
  description = "EC2 Graviton instance type for k3s control/app node"
}

variable "app_node_desired_capacity" {
  type        = number
  default     = 1
  description = "Desired count of k3s app nodes (set 0 to pause compute)"
}

variable "ai_instance_type" {
  type        = string
  default     = "c7g.xlarge"
  description = "EC2 instance type for scale-to-zero Ollama AI worker node"
}

variable "ai_node_desired_capacity" {
  type        = number
  default     = 0
  description = "Scale-to-zero by default (0 = $0 compute until AI demo runs)"
}

variable "use_spot_ai_node" {
  type        = bool
  default     = true
  description = "Use EC2 Spot pricing for the AI inference worker node"
}

# DevSecOps / CI
variable "enable_github_oidc" {
  type        = bool
  default     = false
  description = "Create GitHub Actions OIDC provider and scoped ECR push role"
}

variable "github_repository" {
  type        = string
  default     = "dasBulbul03/SOVEREIGN-AI"
  description = "GitHub repository allowed to assume the OIDC deploy role"
}

# FinOps Alerts
variable "monthly_budget_usd" {
  type        = number
  default     = 15
  description = "Monthly AWS cost budget alert threshold in USD"
}

variable "anomaly_threshold_usd" {
  type        = number
  default     = 5
  description = "Minimum dollar impact for Cost Anomaly Detection alerts"
}

variable "alert_email" {
  type        = string
  default     = ""
  description = "Email address subscribed to AWS Budgets and Anomaly SNS alerts"
}
