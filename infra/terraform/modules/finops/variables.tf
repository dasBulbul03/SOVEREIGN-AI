variable "name_prefix" {
  type = string
}

variable "account_id" {
  type = string
}

variable "monthly_budget_usd" {
  type    = number
  default = 15
}

variable "anomaly_threshold_usd" {
  type    = number
  default = 5
}

variable "alert_email" {
  type    = string
  default = ""
}

variable "tags" {
  type = map(string)
}
