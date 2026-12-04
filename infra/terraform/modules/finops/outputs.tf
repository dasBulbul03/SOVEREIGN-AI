output "finops_sns_topic_arn" {
  value = aws_sns_topic.finops_alerts.arn
}

output "budget_name" {
  value = aws_budgets_budget.monthly_cost.name
}
