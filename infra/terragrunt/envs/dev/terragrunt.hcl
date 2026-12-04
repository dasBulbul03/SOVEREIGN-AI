include "root" {
  path = find_in_parent_folders("root.hcl")
}

terraform {
  source = "../../../terraform"
}

inputs = {
  enable_nat_gateway        = false
  enable_vpc_endpoints      = false
  enable_rds                = false
  enable_alb_waf            = false
  app_instance_type         = "t4g.medium"
  app_node_desired_capacity = 1
  ai_instance_type          = "c7g.xlarge"
  ai_node_desired_capacity  = 0
  use_spot_ai_node          = true
  monthly_budget_usd        = 15
  anomaly_threshold_usd     = 5
}
