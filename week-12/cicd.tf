# The Week 10 OIDC role is referenced, not managed: Terraform only adds the
# extra permissions the blue/green deploy script needs, scoped to this
# environment's listeners, services and roles. Destroying week-12 removes them.
data "aws_iam_role" "github_deploy" {
  name = var.github_deploy_role_name
}

resource "aws_iam_role_policy" "github_bluegreen" {
  name = "${var.name}-bluegreen-deploy"
  role = data.aws_iam_role.github_deploy.name

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "ReadAlbState" # Describe* has no resource-level permissions
        Effect = "Allow"
        Action = [
          "elasticloadbalancing:DescribeLoadBalancers",
          "elasticloadbalancing:DescribeListeners",
          "elasticloadbalancing:DescribeTargetGroups",
          "elasticloadbalancing:DescribeTargetHealth",
        ]
        Resource = "*"
      },
      {
        Sid      = "ShiftTraffic"
        Effect   = "Allow"
        Action   = "elasticloadbalancing:ModifyListener"
        Resource = [aws_lb_listener.prod.arn, aws_lb_listener.test.arn]
      },
      {
        Sid      = "TaskDefinitions"
        Effect   = "Allow"
        Action   = ["ecs:RegisterTaskDefinition", "ecs:DescribeTaskDefinition"]
        Resource = "*"
      },
      {
        Sid      = "UpdateColourServices"
        Effect   = "Allow"
        Action   = ["ecs:DescribeServices", "ecs:UpdateService"]
        Resource = [for s in aws_ecs_service.color : s.id]
      },
      {
        Sid      = "PassOnlyThisAppsRoles"
        Effect   = "Allow"
        Action   = "iam:PassRole"
        Resource = [aws_iam_role.task.arn, aws_iam_role.execution.arn]
        Condition = {
          StringEquals = { "iam:PassedToService" = "ecs-tasks.amazonaws.com" }
        }
      },
    ]
  })
}
