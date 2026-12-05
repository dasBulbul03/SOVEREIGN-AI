data "aws_ssm_parameter" "al2023_arm64" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-arm64"
}

# Security Groups (zero SSH port 22 — SSM Session Manager only)
resource "aws_security_group" "alb" {
  count       = var.enable_alb_waf ? 1 : 0
  name        = "${var.name_prefix}-alb-sg"
  description = "HTTPS ingress from allowed clients to SOVEREIGN-AI ALB"
  vpc_id      = var.vpc_id

  ingress {
    description = "HTTPS from allowed client CIDRs"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = var.allowed_ingress_cidrs
  }

  egress {
    description = "Forward traffic to k3s app ingress port"
    from_port   = 30080
    to_port     = 30080
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }

  tags = merge(var.tags, {
    Name = "${var.name_prefix}-alb-sg"
  })
}

resource "aws_security_group" "app_nodes" {
  name        = "${var.name_prefix}-k3s-app-sg"
  description = "Zero-trust SG for k3s control/app nodes (SSM-only, no SSH)"
  vpc_id      = var.vpc_id

  ingress {
    description = "Intra-cluster k3s communication (API, kubelet, Flannel)"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    self        = true
  }

  dynamic "ingress" {
    for_each = var.enable_alb_waf ? [1] : []
    content {
      description     = "NodePort ingress from ALB only"
      from_port       = 30080
      to_port         = 30080
      protocol        = "tcp"
      security_groups = [aws_security_group.alb[0].id]
    }
  }

  egress {
    description = "Allow internal VPC traffic (DB, EFS, Qdrant, Ollama, VPC endpoints)"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = [var.vpc_cidr]
  }

  dynamic "egress" {
    for_each = var.enable_nat_gateway ? [1] : []
    content {
      description = "Optional HTTPS egress via NAT Gateway for initial package bootstrap"
      from_port   = 443
      to_port     = 443
      protocol    = "tcp"
      cidr_blocks = ["0.0.0.0/0"]
    }
  }

  tags = merge(var.tags, {
    Name = "${var.name_prefix}-k3s-app-sg"
  })
}

resource "aws_security_group" "ai_nodes" {
  name        = "${var.name_prefix}-k3s-ai-sg"
  description = "Zero-trust SG for scale-to-zero Ollama AI worker nodes"
  vpc_id      = var.vpc_id

  ingress {
    description     = "Allow Ollama inference and k3s node traffic from app nodes only"
    from_port       = 0
    to_port         = 0
    protocol        = "-1"
    security_groups = [aws_security_group.app_nodes.id]
  }

  egress {
    description = "Allow responses and VPC endpoint traffic inside VPC"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = [var.vpc_cidr]
  }

  tags = merge(var.tags, {
    Name = "${var.name_prefix}-k3s-ai-sg"
  })
}

# Least-privilege IAM Role for k3s EC2 nodes
data "aws_iam_policy_document" "ec2_assume" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "k3s_node" {
  name               = "${var.name_prefix}-k3s-node-role"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume.json
  tags               = var.tags
}

resource "aws_iam_role_policy_attachment" "ssm_core" {
  role       = aws_iam_role.k3s_node.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

data "aws_iam_policy_document" "k3s_node_scoped" {
  statement {
    sid       = "ECRAuth"
    effect    = "Allow"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }

  statement {
    sid    = "ECRPullProjectImagesOnly"
    effect = "Allow"
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:BatchGetImage",
      "ecr:GetDownloadUrlForLayer",
    ]
    resources = var.ecr_repository_arns
  }

  statement {
    sid       = "ReadAppSecretsOnly"
    effect    = "Allow"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [var.app_secret_arn]
  }

  statement {
    sid    = "DecryptAppSecretsAndEBS"
    effect = "Allow"
    actions = [
      "kms:Decrypt",
      "kms:DescribeKey",
      "kms:GenerateDataKeyWithoutPlaintext",
    ]
    resources = [var.kms_key_arn]
  }
}

resource "aws_iam_role_policy" "k3s_node_scoped" {
  name   = "${var.name_prefix}-k3s-node-scoped-policy"
  role   = aws_iam_role.k3s_node.id
  policy = data.aws_iam_policy_document.k3s_node_scoped.json
}

resource "aws_iam_instance_profile" "k3s_node" {
  name = "${var.name_prefix}-k3s-node-profile"
  role = aws_iam_role.k3s_node.name
  tags = var.tags
}

resource "random_password" "k3s_token" {
  length  = 32
  special = false
}

# Launch Template: k3s Control/App Node (Graviton ARM64, IMDSv2 hop=2, Standard T4g credits)
resource "aws_launch_template" "k3s_app" {
  #checkov:skip=CKV_AWS_341:IMDSv2 hop limit 2 is required so containerized k3s workloads can reach IMDSv2 safely
  name_prefix   = "${var.name_prefix}-k3s-app-"
  image_id      = data.aws_ssm_parameter.al2023_arm64.value
  instance_type = var.app_instance_type

  iam_instance_profile {
    arn = aws_iam_instance_profile.k3s_node.arn
  }

  vpc_security_group_ids = [aws_security_group.app_nodes.id]

  # FinOps guard: prevent silent T4g unlimited surplus CPU credit billing.
  credit_specification {
    cpu_credits = "standard"
  }

  # DevSecOps guard: enforce IMDSv2 with hop limit 2 so containers can reach IMDS cleanly.
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
    instance_metadata_tags      = "enabled"
  }

  block_device_mappings {
    device_name = "/dev/xvda"
    ebs {
      volume_size           = 30
      volume_type           = "gp3"
      encrypted             = true
      kms_key_id            = var.kms_key_arn
      delete_on_termination = true
    }
  }

  monitoring {
    enabled = true
  }

  user_data = base64encode(<<-EOF
    #!/bin/bash
    set -euo pipefail
    dnf update -y || true
    # Harden sysctl defaults for Kubernetes workloads
    cat <<'SYSCTL' >/etc/sysctl.d/99-k3s-sovereign.conf
    net.ipv4.ip_forward = 1
    net.bridge.bridge-nf-call-iptables = 1
    SYSCTL
    sysctl --system || true

    # Install k3s control-plane + single-node worker (requires outbound HTTPS or pre-cached binary)
    export K3S_TOKEN="${random_password.k3s_token.result}"
    export INSTALL_K3S_EXEC="server --write-kubeconfig-mode 640 --node-label sovereign.ai/tier=app"
    if command -v curl >/dev/null 2>&1; then
      curl -sfL https://get.k3s.io | sh - || true
    fi
  EOF
  )

  tag_specifications {
    resource_type = "instance"
    tags = merge(var.tags, {
      Name = "${var.name_prefix}-k3s-app"
      Tier = "app"
    })
  }

  tag_specifications {
    resource_type = "volume"
    tags = merge(var.tags, {
      Name = "${var.name_prefix}-k3s-app-ebs"
    })
  }
}

resource "aws_autoscaling_group" "k3s_app" {
  name                      = "${var.name_prefix}-k3s-app-asg"
  min_size                  = var.app_node_desired_capacity
  max_size                  = max(var.app_node_desired_capacity, 2)
  desired_capacity          = var.app_node_desired_capacity
  vpc_zone_identifier       = var.private_app_subnet_ids
  health_check_type         = var.enable_alb_waf ? "ELB" : "EC2"
  health_check_grace_period = 300
  target_group_arns         = var.enable_alb_waf ? [aws_lb_target_group.app[0].arn] : []

  launch_template {
    id      = aws_launch_template.k3s_app.id
    version = "$Latest"
  }

  instance_refresh {
    strategy = "Rolling"
    preferences {
      min_healthy_percentage = 50
    }
  }

  tag {
    key                 = "Name"
    value               = "${var.name_prefix}-k3s-app"
    propagate_at_launch = true
  }

  dynamic "tag" {
    for_each = var.tags
    content {
      key                 = tag.key
      value               = tag.value
      propagate_at_launch = true
    }
  }
}

# Scale-to-Zero AI Inference Node (desired_capacity = 0 by default -> $0 compute when idle)
resource "aws_launch_template" "k3s_ai" {
  #checkov:skip=CKV_AWS_341:IMDSv2 hop limit 2 is required so containerized k3s workloads can reach IMDSv2 safely
  name_prefix   = "${var.name_prefix}-k3s-ai-"
  image_id      = data.aws_ssm_parameter.al2023_arm64.value
  instance_type = var.ai_instance_type

  iam_instance_profile {
    arn = aws_iam_instance_profile.k3s_node.arn
  }

  vpc_security_group_ids = [aws_security_group.ai_nodes.id]

  dynamic "instance_market_options" {
    for_each = var.use_spot_ai_node ? [1] : []
    content {
      market_type = "spot"
    }
  }

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
    instance_metadata_tags      = "enabled"
  }

  block_device_mappings {
    device_name = "/dev/xvda"
    ebs {
      volume_size           = 50
      volume_type           = "gp3"
      encrypted             = true
      kms_key_id            = var.kms_key_arn
      delete_on_termination = true
    }
  }

  monitoring {
    enabled = true
  }

  tag_specifications {
    resource_type = "instance"
    tags = merge(var.tags, {
      Name = "${var.name_prefix}-k3s-ai"
      Tier = "ai-inference"
    })
  }
}

resource "aws_autoscaling_group" "k3s_ai" {
  name                = "${var.name_prefix}-k3s-ai-asg"
  min_size            = 0
  max_size            = 1
  desired_capacity    = var.ai_node_desired_capacity
  vpc_zone_identifier = var.private_app_subnet_ids
  health_check_type   = "EC2"

  launch_template {
    id      = aws_launch_template.k3s_ai.id
    version = "$Latest"
  }

  tag {
    key                 = "Name"
    value               = "${var.name_prefix}-k3s-ai"
    propagate_at_launch = true
  }

  dynamic "tag" {
    for_each = var.tags
    content {
      key                 = tag.key
      value               = tag.value
      propagate_at_launch = true
    }
  }
}

# Optional Modern AWS Edge: Application Load Balancer + AWS WAFv2
resource "aws_lb" "app" {
  #checkov:skip=CKV2_AWS_76:AWSManagedRulesKnownBadInputsRuleSet is attached via conditional aws_wafv2_web_acl_association when enable_alb_waf=true
  count                      = var.enable_alb_waf ? 1 : 0
  name                       = "${var.name_prefix}-alb"
  internal                   = false
  load_balancer_type         = "application"
  security_groups            = [aws_security_group.alb[0].id]
  subnets                    = var.public_subnet_ids
  drop_invalid_header_fields = true
  enable_deletion_protection = false

  tags = var.tags
}

resource "aws_lb_target_group" "app" {
  count    = var.enable_alb_waf ? 1 : 0
  name     = "${var.name_prefix}-tg"
  port     = 30080
  protocol = "HTTP"
  vpc_id   = var.vpc_id

  health_check {
    path                = "/api/v1/health"
    port                = "30080"
    healthy_threshold   = 2
    unhealthy_threshold = 3
    interval            = 30
  }

  tags = var.tags
}

resource "aws_lb_listener" "https" {
  count             = var.enable_alb_waf && var.acm_certificate_arn != "" ? 1 : 0
  load_balancer_arn = aws_lb.app[0].arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = var.acm_certificate_arn

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app[0].arn
  }
}

resource "aws_wafv2_web_acl" "app" {
  count       = var.enable_alb_waf ? 1 : 0
  name        = "${var.name_prefix}-waf"
  description = "AWS Managed Rules + Rate Limiting for SOVEREIGN-AI"
  scope       = "REGIONAL"

  default_action {
    allow {}
  }

  rule {
    name     = "AWSManagedRulesCommonRuleSet"
    priority = 1
    override_action {
      none {}
    }
    statement {
      managed_rule_group_statement {
        name        = "AWSManagedRulesCommonRuleSet"
        vendor_name = "AWS"
      }
    }
    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "${var.name_prefix}-common-rules"
      sampled_requests_enabled   = true
    }
  }

  rule {
    name     = "AWSManagedRulesKnownBadInputsRuleSet"
    priority = 2
    override_action {
      none {}
    }
    statement {
      managed_rule_group_statement {
        name        = "AWSManagedRulesKnownBadInputsRuleSet"
        vendor_name = "AWS"
      }
    }
    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "${var.name_prefix}-known-bad-inputs"
      sampled_requests_enabled   = true
    }
  }

  rule {
    name     = "RateLimitPerIP"
    priority = 3
    action {
      block {}
    }
    statement {
      rate_based_statement {
        limit              = 1000
        aggregate_key_type = "IP"
      }
    }
    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "${var.name_prefix}-rate-limit"
      sampled_requests_enabled   = true
    }
  }

  visibility_config {
    cloudwatch_metrics_enabled = true
    metric_name                = "${var.name_prefix}-waf"
    sampled_requests_enabled   = true
  }

  tags = var.tags
}

resource "aws_cloudwatch_log_group" "waf" {
  count             = var.enable_alb_waf ? 1 : 0
  name              = "aws-waf-logs-${var.name_prefix}"
  retention_in_days = 365
  kms_key_id        = var.kms_key_arn

  tags = var.tags
}

resource "aws_wafv2_web_acl_logging_configuration" "app" {
  count                   = var.enable_alb_waf ? 1 : 0
  log_destination_configs = [aws_cloudwatch_log_group.waf[0].arn]
  resource_arn            = aws_wafv2_web_acl.app[0].arn
}

resource "aws_wafv2_web_acl_association" "app" {
  count        = var.enable_alb_waf ? 1 : 0
  resource_arn = aws_lb.app[0].arn
  web_acl_arn  = aws_wafv2_web_acl.app[0].arn
}
