data "aws_ecr_repository" "api" {
  name = "property-api" # already exists; never created/destroyed by Terraform
}

resource "aws_cloudwatch_log_group" "api" {
  name              = "/ecs/${var.name}"
  retention_in_days = 14
}

resource "aws_ecs_cluster" "this" {
  name = var.name

  setting {
    name  = "containerInsights"
    value = "enabled"
  }
}

resource "aws_ecs_task_definition" "api" {
  family                   = var.name
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = "256"
  memory                   = "512"
  execution_role_arn       = aws_iam_role.execution.arn
  task_role_arn            = aws_iam_role.task.arn

  # Images are built with --platform linux/amd64; say so explicitly.
  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "X86_64"
  }

  container_definitions = jsonencode([{
    name         = "property-api"
    image        = "${data.aws_ecr_repository.api.repository_url}:${var.image_tag}"
    essential    = true
    portMappings = [{ containerPort = 8080, protocol = "tcp" }]
    environment = [
      { name = "PROPERTIES_TABLE", value = aws_dynamodb_table.properties.name },
      { name = "AWS_REGION", value = var.region },
    ]
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = aws_cloudwatch_log_group.api.name
        awslogs-region        = var.region
        awslogs-stream-prefix = "api"
      }
    }
  }])
}

locals {
  # Blue starts live with the full count, green starts idle at 0.
  initial_count = { blue = var.desired_count, green = 0 }
}

resource "aws_ecs_service" "color" {
  for_each = toset(["blue", "green"])

  name                    = "propertylite-${each.key}"
  cluster                 = aws_ecs_cluster.this.id
  task_definition         = aws_ecs_task_definition.api.arn
  desired_count           = local.initial_count[each.key]
  launch_type             = "FARGATE"
  platform_version        = "LATEST"
  propagate_tags          = "SERVICE"
  enable_ecs_managed_tags = true

  # Fargate spreads tasks across the given subnets/AZs; rebalancing moves them
  # back to an even spread after an AZ comes back.
  availability_zone_rebalancing = "ENABLED"

  health_check_grace_period_seconds  = 30
  deployment_minimum_healthy_percent = 100
  deployment_maximum_percent         = 200

  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  network_configuration {
    subnets          = module.vpc.private_subnets
    security_groups  = [aws_security_group.tasks.id]
    assign_public_ip = false
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.color[each.key].arn
    container_name   = "property-api"
    container_port   = 8080
  }

  wait_for_steady_state = true

  # After the first apply, which revision runs and how many tasks each colour
  # has are owned by the blue/green deploy script (CI), not by Terraform.
  lifecycle {
    ignore_changes = [task_definition, desired_count]
  }

  depends_on = [aws_lb_listener.prod, aws_lb_listener.test, aws_iam_role_policy_attachment.execution]
}
