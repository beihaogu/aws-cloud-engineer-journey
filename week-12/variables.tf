variable "region" {
  type    = string
  default = "us-east-2"
}

variable "account_id" {
  description = "Workload account. The provider refuses to plan/apply anywhere else."
  type        = string
  default     = "374186048566"
}

variable "name" {
  description = "Prefix for every resource name."
  type        = string
  default     = "propertylite-prod"
}

variable "azs" {
  type    = list(string)
  default = ["us-east-2a", "us-east-2b"]
}

variable "image_tag" {
  description = "Tag in the existing property-api ECR repo used for the initial task definition. Must already be pushed before the first apply. CI registers later revisions itself."
  type        = string
}

variable "desired_count" {
  description = "Tasks in the live colour. Two, one per AZ."
  type        = number
  default     = 2
}

variable "alert_email" {
  description = "Email address subscribed to the alerts SNS topic (set in terraform.tfvars, which is gitignored)."
  type        = string
}

variable "cpu_alarm_threshold" {
  type    = number
  default = 70
}

variable "github_deploy_role_name" {
  description = "OIDC role created in Week 10 (not managed here, only referenced)."
  type        = string
  default     = "github-actions-deploy-role"
}
