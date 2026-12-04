output "efs_id" {
  value = aws_efs_file_system.workspace.id
}

output "efs_arn" {
  value = aws_efs_file_system.workspace.arn
}

output "rds_endpoint" {
  value = try(aws_db_instance.postgres[0].endpoint, null)
}

output "rds_master_secret_arn" {
  value = try(aws_db_instance.postgres[0].master_user_secret[0].secret_arn, null)
}
