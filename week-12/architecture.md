# PropertyLite — production architecture (Week 12)

One Terraform configuration (`week-12/*.tf`) that consolidates Weeks 1–11 into a
single production environment in **us-east-2**, account **374186048566**.

## Final-state diagram

```mermaid
flowchart TB
    user([Users]) -->|HTTP :80| alb
    gha([GitHub Actions<br/>OIDC role]) -->|push image :sha| ecr[(ECR<br/>property-api<br/>pre-existing)]
    gha -->|register task def,<br/>update service,<br/>shift weights| alb
    gha -.->|smoke test :8080| alb

    subgraph vpc["VPC 10.12.0.0/16 (propertylite-prod-vpc)"]
        subgraph pub["Public subnets"]
            alb["Application Load Balancer<br/>:80 prod — weighted forward blue/green<br/>:8080 test — always the idle colour"]
            nat["NAT Gateway<br/>(single, us-east-2a)"]
        end
        subgraph a["us-east-2a — private 10.12.11.0/24"]
            ta1["blue task"]
            ga1["green task<br/>(0 when idle)"]
        end
        subgraph b["us-east-2b — private 10.12.12.0/24"]
            tb1["blue task"]
            gb1["green task<br/>(0 when idle)"]
        end
        ddbep{{"Gateway endpoints<br/>DynamoDB + S3 (free)"}}
    end

    alb -->|tg propertylite-prod-blue| ta1 & tb1
    alb -->|tg propertylite-prod-green| ga1 & gb1
    ta1 & tb1 & ga1 & gb1 -->|GetItem / Scan<br/>task role| ddbep --> ddb[(DynamoDB<br/>Properties<br/>PK L_ListingID<br/>PITR on)]
    ta1 & tb1 -->|ECR API, CloudWatch Logs| nat --> igw([Internet Gateway])

    subgraph obs["Observability"]
        cw["CloudWatch dashboard<br/>propertylite-prod"]
        alarms["Alarms: live-service CPU > 70%<br/>ALB 5xx >= 5/min"]
        sns["SNS propertylite-prod-alerts<br/>→ email"]
        ci["Container Insights"]
    end
    alarms --> sns
```

## What was consolidated vs. replaced

| Week | Built then | In the capstone |
|---|---|---|
| 1–2 | Account hardening, least-privilege IAM | Kept: every role here is scoped (task role = 2 DynamoDB actions on 1 table; CI policy = 2 listeners, 2 services, 2 roles). Provider has `allowed_account_ids` so Terraform cannot touch another account. |
| 3 | PropertyLite on a single EC2 instance | **Replaced** by ECS Fargate (no hosts to patch). |
| 4 | DynamoDB `Properties` table, RDS | Kept DynamoDB. The table no longer existed (`aws dynamodb list-tables` → `[]`), so it is **created** by Terraform (not imported) and seeded from `rets_property_sample.csv`. RDS not used. |
| 5 | VPC, public/private subnets, NAT, bastion | Kept the pattern via `terraform-aws-modules/vpc`; bastion **dropped** (no hosts). Added free S3/DynamoDB gateway endpoints. |
| 6 | ALB + ASG of EC2 | ALB kept, **retargeted** at ECS (`target_type = ip`); ASG replaced by ECS service scheduling. |
| 7 | Lambda / SQS | Not part of PropertyLite's request path; not consolidated. |
| 8 | Terraform VPC | Same module, now with private subnets + NAT. |
| 9 | ECS Fargate in public subnets with public IPs | Tasks moved to **private** subnets, no public IPs, only reachable from the ALB SG. |
| 10 | GitHub Actions + OIDC, `--force-new-deployment` of `:latest` | Same OIDC role; pipeline now pushes an **immutable sha tag** and does a health-gated **blue/green** cutover. |
| 11 | Dashboard (separate JSON), CPU alarm, SNS | Rebuilt in Terraform with `jsonencode` (no JSON file), pointed at the final names; alarm uses metric math so it follows whichever colour is live. |

## Key design decisions

- **Two ECS services + two target groups instead of CodeDeploy.** A weighted
  forward action on the prod listener lets the deploy script do 0 → 10 → 100 %
  and roll back with one API call. Terraform owns the initial state only:
  `ignore_changes` on listener actions and on the services' `task_definition` /
  `desired_count`, so a later `terraform apply` never fights the pipeline.
- **Test listener on :8080** always points at the idle colour, so a new version
  is smoke-tested through the real ALB before it gets production traffic.
- **Version = commit sha**, baked into the image (`APP_VERSION` build arg) and
  returned by `/health`. CI, the deploy script and the drills all assert on it.
- **Single NAT gateway** (cost). This is the main known reliability gap; see
  [runbooks/az-failure.md](runbooks/az-failure.md#known-gap-single-nat-gateway).
- **Local Terraform state** (gitignored) because this is a single-person
  capstone. A team setup would use an S3 backend with locking.
