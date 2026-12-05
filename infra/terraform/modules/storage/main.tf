resource "aws_security_group" "efs" {
  name        = "${var.name_prefix}-efs-sg"
  description = "Allow NFS from SOVEREIGN-AI app nodes only"
  vpc_id      = var.vpc_id

  ingress {
    description     = "NFS from k3s app nodes"
    from_port       = 2049
    to_port         = 2049
    protocol        = "tcp"
    security_groups = [var.app_security_group_id]
  }

  egress {
    description = "Allow outbound responses to app nodes"
    from_port   = 2049
    to_port     = 2049
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }

  tags = merge(var.tags, {
    Name = "${var.name_prefix}-efs-sg"
  })
}

resource "aws_efs_file_system" "workspace" {
  creation_token   = "${var.name_prefix}-workspace-data"
  encrypted        = true
  kms_key_id       = var.kms_key_arn
  throughput_mode  = "bursting"
  performance_mode = "generalPurpose"

  lifecycle_policy {
    transition_to_ia = "AFTER_30_DAYS"
  }

  lifecycle_policy {
    transition_to_primary_storage_class = "AFTER_1_ACCESS"
  }

  tags = merge(var.tags, {
    Name = "${var.name_prefix}-efs-workspace"
  })
}

resource "aws_efs_backup_policy" "workspace" {
  file_system_id = aws_efs_file_system.workspace.id

  backup_policy {
    status = "ENABLED"
  }
}

resource "aws_efs_mount_target" "workspace" {
  count           = length(var.isolated_data_subnet_ids)
  file_system_id  = aws_efs_file_system.workspace.id
  subnet_id       = var.isolated_data_subnet_ids[count.index]
  security_groups = [aws_security_group.efs.id]
}

# Optional managed Amazon RDS PostgreSQL 16 (disable for FinOps dev; enable for Modern AWS prod)
resource "aws_db_subnet_group" "postgres" {
  count       = var.enable_rds ? 1 : 0
  name        = "${var.name_prefix}-rds-subnet-group"
  description = "Isolated data subnets for SOVEREIGN-AI PostgreSQL"
  subnet_ids  = var.isolated_data_subnet_ids

  tags = var.tags
}

resource "aws_security_group" "rds" {
  count       = var.enable_rds ? 1 : 0
  name        = "${var.name_prefix}-rds-sg"
  description = "Allow PostgreSQL 5432 from SOVEREIGN-AI app nodes only"
  vpc_id      = var.vpc_id

  ingress {
    description     = "PostgreSQL from app nodes"
    from_port       = 5432
    to_port         = 5432
    protocol        = "tcp"
    security_groups = [var.app_security_group_id]
  }

  egress {
    description     = "No unsolicited outbound egress from RDS"
    from_port       = 5432
    to_port         = 5432
    protocol        = "tcp"
    security_groups = [var.app_security_group_id]
  }

  tags = merge(var.tags, {
    Name = "${var.name_prefix}-rds-sg"
  })
}

data "aws_iam_policy_document" "rds_monitoring_assume" {
  count = var.enable_rds ? 1 : 0

  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["monitoring.rds.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "rds_monitoring" {
  count              = var.enable_rds ? 1 : 0
  name               = "${var.name_prefix}-rds-monitoring-role"
  assume_role_policy = data.aws_iam_policy_document.rds_monitoring_assume[0].json
  tags               = var.tags
}

resource "aws_iam_role_policy_attachment" "rds_monitoring" {
  count      = var.enable_rds ? 1 : 0
  role       = aws_iam_role.rds_monitoring[0].name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonRDSEnhancedMonitoringRole"
}

resource "aws_db_parameter_group" "postgres" {
  count       = var.enable_rds ? 1 : 0
  name        = "${var.name_prefix}-pg16-params"
  family      = "postgres16"
  description = "Audit and query logging parameters for SOVEREIGN-AI PostgreSQL 16"

  parameter {
    name  = "log_statement"
    value = "ddl"
  }

  parameter {
    name  = "log_min_duration_statement"
    value = "1000"
  }

  parameter {
    name  = "rds.force_ssl"
    value = "1"
  }

  tags = var.tags
}

resource "aws_db_instance" "postgres" {
  #checkov:skip=CKV_AWS_157:Multi-AZ is parameterized via var.rds_multi_az (false in FinOps dev preset to avoid 2x RDS cost; set true for prod)
  count                                 = var.enable_rds ? 1 : 0
  identifier                            = "${var.name_prefix}-postgres"
  engine                                = "postgres"
  engine_version                        = "16.4"
  instance_class                        = var.rds_instance_class
  allocated_storage                     = 20
  max_allocated_storage                 = 50
  storage_type                          = "gp3"
  storage_encrypted                     = true
  kms_key_id                            = var.kms_key_arn
  db_name                               = "sovereignforge"
  username                              = "sovereignforge"
  manage_master_user_password           = true
  master_user_secret_kms_key_id         = var.kms_key_arn
  db_subnet_group_name                  = aws_db_subnet_group.postgres[0].name
  parameter_group_name                  = aws_db_parameter_group.postgres[0].name
  vpc_security_group_ids                = [aws_security_group.rds[0].id]
  publicly_accessible                   = false
  multi_az                              = var.rds_multi_az
  iam_database_authentication_enabled   = true
  backup_retention_period               = 7
  auto_minor_version_upgrade            = true
  copy_tags_to_snapshot                 = true
  deletion_protection                   = var.rds_deletion_protection
  skip_final_snapshot                   = !var.rds_deletion_protection
  final_snapshot_identifier             = var.rds_deletion_protection ? "${var.name_prefix}-postgres-final" : null
  enabled_cloudwatch_logs_exports       = ["postgresql", "upgrade"]
  performance_insights_enabled          = true
  performance_insights_kms_key_id       = var.kms_key_arn
  performance_insights_retention_period = 7
  monitoring_interval                   = 60
  monitoring_role_arn                   = aws_iam_role.rds_monitoring[0].arn

  tags = merge(var.tags, {
    Name = "${var.name_prefix}-postgres"
  })
}
