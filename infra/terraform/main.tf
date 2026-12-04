data "aws_caller_identity" "current" {}

locals {
  name_prefix = "${var.project_name}-${var.environment}"
  account_id  = data.aws_caller_identity.current.account_id

  common_tags = {
    Project     = var.project_name
    Environment = var.environment
    ManagedBy   = "terraform"
    CostCenter  = "sovereign-ai-finops"
    Security    = "zero-egress-k3s"
  }
}

module "security" {
  source = "./modules/security"

  name_prefix        = local.name_prefix
  aws_region         = var.aws_region
  account_id         = local.account_id
  enable_github_oidc = var.enable_github_oidc
  github_repository  = var.github_repository
  tags               = local.common_tags
}

module "network" {
  source = "./modules/network"

  name_prefix          = local.name_prefix
  aws_region           = var.aws_region
  account_id           = local.account_id
  vpc_cidr             = var.vpc_cidr
  enable_nat_gateway   = var.enable_nat_gateway
  enable_vpc_endpoints = var.enable_vpc_endpoints
  kms_key_arn          = module.security.kms_key_arn
  tags                 = local.common_tags
}

module "compute" {
  source = "./modules/compute_k3s"

  name_prefix               = local.name_prefix
  vpc_id                    = module.network.vpc_id
  vpc_cidr                  = module.network.vpc_cidr
  public_subnet_ids         = module.network.public_subnet_ids
  private_app_subnet_ids    = module.network.private_app_subnet_ids
  kms_key_arn               = module.security.kms_key_arn
  ecr_repository_arns       = module.security.ecr_repository_arns
  app_secret_arn            = module.security.app_secret_arn
  app_instance_type         = var.app_instance_type
  app_node_desired_capacity = var.app_node_desired_capacity
  ai_instance_type          = var.ai_instance_type
  ai_node_desired_capacity  = var.ai_node_desired_capacity
  use_spot_ai_node          = var.use_spot_ai_node
  enable_nat_gateway        = var.enable_nat_gateway
  enable_alb_waf            = var.enable_alb_waf
  acm_certificate_arn       = var.acm_certificate_arn
  allowed_ingress_cidrs     = var.allowed_ingress_cidrs
  tags                      = local.common_tags
}

module "storage" {
  source = "./modules/storage"

  name_prefix              = local.name_prefix
  vpc_id                   = module.network.vpc_id
  vpc_cidr                 = module.network.vpc_cidr
  isolated_data_subnet_ids = module.network.isolated_data_subnet_ids
  app_security_group_id    = module.compute.app_security_group_id
  kms_key_arn              = module.security.kms_key_arn
  enable_rds               = var.enable_rds
  tags                     = local.common_tags
}

module "finops" {
  source = "./modules/finops"
  providers = {
    aws.billing = aws.billing
  }

  name_prefix           = local.name_prefix
  account_id            = local.account_id
  monthly_budget_usd    = var.monthly_budget_usd
  anomaly_threshold_usd = var.anomaly_threshold_usd
  alert_email           = var.alert_email
  tags                  = local.common_tags
}
