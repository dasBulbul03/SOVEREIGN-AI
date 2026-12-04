include "root" {
  path = find_in_parent_folders("root.hcl")
}

terraform {
  source = "../../../terraform"
}

inputs = {
  enable_nat_gateway        = false
  enable_vpc_endpoints      = true
  enable_rds                = true
  enable_alb_waf            = true
  app_instance_type         = "t4g.large"
  app_node_desired_capacity = 2
  ai_instance_type          = "c7g.xlarge"
  ai_node_desired_capacity  = 1
  use_spot_ai_node          = true
  enable_github_oidc        = true
  monthly_budget_usd        = 75
  anomaly_threshold_usd     = 10
}
