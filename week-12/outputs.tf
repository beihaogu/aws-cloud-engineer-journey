output "alb_dns_name" {
  value = aws_lb.this.dns_name
}

output "prod_url" {
  value = "http://${aws_lb.this.dns_name}"
}

output "test_url" {
  description = "Test listener: always the idle colour"
  value       = "http://${aws_lb.this.dns_name}:8080"
}

output "cluster_name" {
  value = aws_ecs_cluster.this.name
}

output "service_names" {
  value = { for c, s in aws_ecs_service.color : c => s.name }
}

output "target_group_arns" {
  value = { for c, tg in aws_lb_target_group.color : c => tg.arn }
}

output "prod_listener_arn" {
  value = aws_lb_listener.prod.arn
}

output "test_listener_arn" {
  value = aws_lb_listener.test.arn
}

output "private_subnets_by_az" {
  value = zipmap(module.vpc.azs, module.vpc.private_subnets)
}

output "properties_table" {
  value = aws_dynamodb_table.properties.name
}

output "dashboard_url" {
  value = "https://${var.region}.console.aws.amazon.com/cloudwatch/home?region=${var.region}#dashboards/dashboard/${aws_cloudwatch_dashboard.main.dashboard_name}"
}

output "alerts_topic_arn" {
  value = aws_sns_topic.alerts.arn
}
