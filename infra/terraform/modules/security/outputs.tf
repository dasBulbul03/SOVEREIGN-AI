output "kms_key_arn" {
  value = aws_kms_key.main.arn
}

output "ecr_repository_urls" {
  value = { for k, repo in aws_ecr_repository.services : k => repo.repository_url }
}

output "ecr_repository_arns" {
  value = [for repo in aws_ecr_repository.services : repo.arn]
}

output "app_secret_arn" {
  value = aws_secretsmanager_secret.app.arn
}

output "github_ci_role_arn" {
  value = try(aws_iam_role.github_ci[0].arn, null)
}
