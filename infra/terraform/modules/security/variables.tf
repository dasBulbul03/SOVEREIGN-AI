variable "name_prefix" {
  type = string
}

variable "aws_region" {
  type = string
}

variable "account_id" {
  type = string
}

variable "ecr_force_delete" {
  type    = bool
  default = true
}

variable "secret_recovery_window_days" {
  type    = number
  default = 0
}

variable "enable_github_oidc" {
  type    = bool
  default = false
}

variable "github_repository" {
  type    = string
  default = "dasBulbul03/SOVEREIGN-AI"
}

variable "tags" {
  type = map(string)
}
