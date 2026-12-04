variable "name_prefix" {
  type = string
}

variable "aws_region" {
  type = string
}

variable "availability_zones" {
  type    = list(string)
  default = []
}

variable "account_id" {
  type = string
}

variable "vpc_cidr" {
  type = string
}

variable "enable_nat_gateway" {
  type    = bool
  default = false
}

variable "enable_vpc_endpoints" {
  type    = bool
  default = false
}

variable "kms_key_arn" {
  type = string
}

variable "flow_log_retention_days" {
  type    = number
  default = 365
}

variable "tags" {
  type = map(string)
}
