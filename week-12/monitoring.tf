resource "aws_sns_topic" "alerts" {
  name = "${var.name}-alerts"
}

# Stays "PendingConfirmation" until the link in the AWS email is clicked.
resource "aws_sns_topic_subscription" "email" {
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

locals {
  alb_dim = aws_lb.this.arn_suffix
  tg_dim  = { for c, tg in aws_lb_target_group.color : c => tg.arn_suffix }
  svc     = { for c, s in aws_ecs_service.color : c => s.name }
}

# CPU of whichever colour is live. Metric math MAX() over both services, so
# the alarm keeps working after every blue/green cutover; the idle colour has
# 0 tasks and simply reports no data.
resource "aws_cloudwatch_metric_alarm" "cpu_high" {
  alarm_name          = "${var.name}-cpu-high"
  alarm_description   = "PropertyLite live service average CPU > ${var.cpu_alarm_threshold}% for 3 minutes"
  comparison_operator = "GreaterThanThreshold"
  threshold           = var.cpu_alarm_threshold
  evaluation_periods  = 3
  datapoints_to_alarm = 3
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  ok_actions          = [aws_sns_topic.alerts.arn]

  metric_query {
    id          = "cpu"
    expression  = "MAX([blue, green])"
    label       = "Live service CPU %"
    return_data = true
  }

  dynamic "metric_query" {
    for_each = local.svc
    content {
      id = metric_query.key
      metric {
        namespace   = "AWS/ECS"
        metric_name = "CPUUtilization"
        period      = 60
        stat        = "Average"
        dimensions = {
          ClusterName = aws_ecs_cluster.this.name
          ServiceName = metric_query.value
        }
      }
    }
  }
}

# 5xx returned by the ALB itself (502/503 = no healthy target): the signal that
# matters during a bad deploy or an AZ failure.
resource "aws_cloudwatch_metric_alarm" "alb_5xx" {
  alarm_name          = "${var.name}-alb-5xx"
  alarm_description   = "ALB returned >= 5 5xx responses in a minute"
  namespace           = "AWS/ApplicationELB"
  metric_name         = "HTTPCode_ELB_5XX_Count"
  dimensions          = { LoadBalancer = local.alb_dim }
  statistic           = "Sum"
  period              = 60
  evaluation_periods  = 1
  threshold           = 5
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  ok_actions          = [aws_sns_topic.alerts.arn]
}

resource "aws_cloudwatch_dashboard" "main" {
  dashboard_name = var.name

  dashboard_body = jsonencode({
    widgets = [
      {
        type = "text", x = 0, y = 0, width = 24, height = 2
        properties = {
          markdown = "## PropertyLite — prod (${var.region})\nALB `${aws_lb.this.dns_name}` · cluster `${aws_ecs_cluster.this.name}` · live colour = the target group with HealthyHostCount > 0"
        }
      },
      {
        type = "metric", x = 0, y = 2, width = 12, height = 6
        properties = {
          title       = "ECS CPU % (blue vs green)", region = var.region, stat = "Average", period = 60
          yAxis       = { left = { min = 0, max = 100 } }
          metrics     = [for c, s in local.svc : ["AWS/ECS", "CPUUtilization", "ClusterName", aws_ecs_cluster.this.name, "ServiceName", s, { label = c }]]
          annotations = { horizontal = [{ label = "alarm", value = var.cpu_alarm_threshold }] }
        }
      },
      {
        type = "metric", x = 12, y = 2, width = 12, height = 6
        properties = {
          title   = "ECS memory % (blue vs green)", region = var.region, stat = "Average", period = 60
          yAxis   = { left = { min = 0, max = 100 } }
          metrics = [for c, s in local.svc : ["AWS/ECS", "MemoryUtilization", "ClusterName", aws_ecs_cluster.this.name, "ServiceName", s, { label = c }]]
        }
      },
      {
        type = "metric", x = 0, y = 8, width = 8, height = 6
        properties = {
          title   = "Healthy targets per colour", region = var.region, stat = "Minimum", period = 60
          metrics = [for c, tg in local.tg_dim : ["AWS/ApplicationELB", "HealthyHostCount", "TargetGroup", tg, "LoadBalancer", local.alb_dim, { label = c }]]
        }
      },
      {
        type = "metric", x = 8, y = 8, width = 8, height = 6
        properties = {
          title   = "Running tasks (Container Insights)", region = var.region, stat = "Average", period = 60
          metrics = [for c, s in local.svc : ["ECS/ContainerInsights", "RunningTaskCount", "ClusterName", aws_ecs_cluster.this.name, "ServiceName", s, { label = c }]]
        }
      },
      {
        type = "metric", x = 16, y = 8, width = 8, height = 6
        properties = {
          title = "ALB requests & 5xx", region = var.region, stat = "Sum", period = 60
          metrics = [
            ["AWS/ApplicationELB", "RequestCount", "LoadBalancer", local.alb_dim, { label = "requests" }],
            [".", "HTTPCode_ELB_5XX_Count", ".", ".", { label = "ELB 5xx" }],
            [".", "HTTPCode_Target_5XX_Count", ".", ".", { label = "target 5xx" }],
          ]
        }
      },
      {
        type = "metric", x = 0, y = 14, width = 12, height = 6
        properties = {
          title = "ALB target response time (s)", region = var.region, period = 60
          metrics = [
            ["AWS/ApplicationELB", "TargetResponseTime", "LoadBalancer", local.alb_dim, { stat = "p50", label = "p50" }],
            ["...", { stat = "p95", label = "p95" }],
          ]
        }
      },
      {
        type = "metric", x = 12, y = 14, width = 12, height = 6
        properties = {
          title = "DynamoDB Properties table", region = var.region, period = 60
          metrics = [
            ["AWS/DynamoDB", "ConsumedReadCapacityUnits", "TableName", aws_dynamodb_table.properties.name, { stat = "Sum", label = "RCU consumed" }],
            [".", "SuccessfulRequestLatency", "TableName", aws_dynamodb_table.properties.name, "Operation", "Scan", { stat = "Average", label = "Scan latency ms", yAxis = "right" }],
          ]
        }
      },
      {
        type = "alarm", x = 0, y = 20, width = 24, height = 3
        properties = {
          title  = "Alarms"
          alarms = [aws_cloudwatch_metric_alarm.cpu_high.arn, aws_cloudwatch_metric_alarm.alb_5xx.arn]
        }
      },
    ]
  })
}
