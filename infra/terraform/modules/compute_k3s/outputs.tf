output "app_security_group_id" {
  value = aws_security_group.app_nodes.id
}

output "ai_security_group_id" {
  value = aws_security_group.ai_nodes.id
}

output "k3s_app_asg_name" {
  value = aws_autoscaling_group.k3s_app.name
}

output "k3s_ai_asg_name" {
  value = aws_autoscaling_group.k3s_ai.name
}

output "alb_dns_name" {
  value = try(aws_lb.app[0].dns_name, null)
}
