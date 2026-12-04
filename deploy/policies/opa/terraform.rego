package sovereign.terraform

import rego.v1

# 1. Reject any Security Group rule exposing SSH port 22
deny contains msg if {
  some rc in input.resource_changes
  rc.type == "aws_security_group"
  some rule in object.get(rc.change.after, "ingress", [])
  rule.from_port <= 22
  rule.to_port >= 22
  "0.0.0.0/0" in rule.cidr_blocks
  msg := sprintf("Security group %s exposes SSH port 22 to 0.0.0.0/0 (use SSM Session Manager)", [rc.address])
}

# 2. Require IMDSv2 enforced on all Launch Templates
deny contains msg if {
  some rc in input.resource_changes
  rc.type == "aws_launch_template"
  some meta in object.get(rc.change.after, "metadata_options", [])
  meta.http_tokens != "required"
  msg := sprintf("Launch template %s must enforce IMDSv2 (http_tokens = required)", [rc.address])
}

# 3. Require FinOps CostCenter tag on taggable resources
deny contains msg if {
  some rc in input.resource_changes
  rc.change.after.tags_all
  not rc.change.after.tags_all.CostCenter
  msg := sprintf("Resource %s is missing FinOps CostCenter tag", [rc.address])
}
