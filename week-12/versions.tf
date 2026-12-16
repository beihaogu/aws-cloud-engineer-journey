terraform {
  required_version = ">= 1.6"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.90"
    }
  }

  # Local state on purpose for the capstone (it is gitignored). For a team,
  # move this to an S3 backend with a DynamoDB/S3 lock.
}

provider "aws" {
  region = var.region

  # Guard rail: refuse to run against anything but the workload account.
  allowed_account_ids = [var.account_id]

  default_tags {
    tags = {
      Project     = "propertylite"
      Environment = "prod"
      ManagedBy   = "terraform"
      Week        = "12"
    }
  }
}

data "aws_caller_identity" "me" {}
