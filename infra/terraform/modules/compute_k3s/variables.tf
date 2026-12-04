variable "name_prefix" {
  type = string
}

variable "vpc_id" {
  type = string
}

variable "vpc_cidr" {
  type = string
}

variable "public_subnet_ids" {
  type = list(string)
}

variable "private_app_subnet_ids" {
  type = list(string)
}

variable "kms_key_arn" {
  type = string
}

variable "ecr_repository_arns" {
  type = list(string)
}

variable "app_secret_arn" {
  type = string
}

variable "app_instance_type" {
  type    = string
  default = "t4g.medium"
}

variable "app_node_desired_capacity" {
  type    = number
  default = 1
}

variable "ai_instance_type" {
  type    = string
  default = "c7g.xlarge"
}

variable "ai_node_desired_capacity" {
  type    = number
  default = 0
}

variable "use_spot_ai_node" {
  type    = bool
  default = true
}

variable "enable_nat_gateway" {
  type    = bool
  default = false
}

variable "enable_alb_waf" {
  type    = bool
  default = false
}

variable "acm_certificate_arn" {
  type    = string
  default = ""
}

variable "allowed_ingress_cidrs" {
  type    = list(string)
  default = ["0.0.0.0/0"]
}

variable "tags" {
  type = map(string)
}
