output "vpc_id" {
  value = module.network.vpc_id
}

output "ecr_repository_urls" {
  value = module.security.ecr_repository_urls
}

output "app_secret_arn" {
  value = module.security.app_secret_arn
}

output "efs_id" {
  value = module.storage.efs_id
}

output "rds_endpoint" {
  value = module.storage.rds_endpoint
}

output "k3s_app_asg_name" {
  value = module.compute.k3s_app_asg_name
}

output "k3s_ai_asg_name" {
  value = module.compute.k3s_ai_asg_name
}

output "alb_dns_name" {
  value = module.compute.alb_dns_name
}

output "github_ci_role_arn" {
  value = module.security.github_ci_role_arn
}

output "finops_budget_name" {
  value = module.finops.budget_name
}
