locals {
  env_name = basename(get_terragrunt_dir())
}

# Remote S3 state template (uncomment & set bucket after creating bootstrap S3 state bucket)
# remote_state {
#   backend = "s3"
#   generate = {
#     path      = "backend.tf"
#     if_exists = "overwrite_terragrunt"
#   }
#   config = {
#     bucket       = "sovereign-ai-tfstate-${get_aws_account_id()}"
#     key          = "${local.env_name}/terraform.tfstate"
#     region       = "ap-south-1"
#     encrypt      = true
#     use_lockfile = true
#   }
# }

inputs = {
  project_name = "sovereign-ai"
  environment  = local.env_name
  aws_region   = "ap-south-1"
}
