# Week 12 — Capstone: PropertyLite in production

PropertyLite (the Flask property API from Weeks 3–11) running as a
production environment that is **100 % Terraform**. Nothing was created in the console.

- **Network:** VPC with 2 AZs, 2 public + 2 private subnets, 1 NAT gateway
  (`terraform-aws-modules/vpc`), plus free gateway endpoints for DynamoDB and S3.
- **Compute:** ECS Fargate in private subnets behind an internet-facing ALB,
  2 tasks spread over us-east-2a / us-east-2b, Container Insights on.
- **Data:** DynamoDB `Properties` (PK `L_ListingID`, String), seeded from
  `rets_property_sample.csv`. `load_properties()` now scans the table instead of reading the CSV.
- **IAM:** the task role can call only `dynamodb:GetItem` and `dynamodb:Scan` on that one table.
- **CI/CD:** a push to `main` builds, pushes `property-api:<sha>` and does a
  health-gated **blue/green** cutover with automatic abort.
- **Monitoring:** dashboard, CPU alarm and ALB-5xx alarm wired to an SNS email
  topic, all written with `jsonencode` in Terraform.
- **Depth items:** (a) blue/green with rollback and (b) an AZ-failure drill
  with measured RTO/RPO. Both were run live; the numbers are below.

Docs: [architecture.md](architecture.md) (diagram + what was consolidated) ·
[runbooks/blue-green-deploy-and-rollback.md](runbooks/blue-green-deploy-and-rollback.md) ·
[runbooks/az-failure.md](runbooks/az-failure.md)

## Results at a glance

| What | Measured |
|---|---|
| `terraform apply` from scratch | 52 resources, **4 min 10 s** |
| Push-to-prod via CI (blue/green, 10 % canary) | **252 s** total, 61 s cutover, **0 failed requests** |
| Blue/green cutover during a 156 req/s load test | **65 605 / 65 605 HTTP 200** |
| Bad version (`/health` → 500) | Blocked before any traffic; broken target group got **0 requests** |
| Rollback: warm / cold standby | **21 s** / **71 s** |
| ALB weight-change propagation | 11.9–16.5 s (4 measurements) |
| AZ failure, tasks stopped | User outage **0 s**, capacity back in **82 s** |
| AZ failure, subnet unreachable | User outage **9.6 s** (4 requests), **no self-heal**. Capacity back **45 s** after the runbook action |
| RPO (both AZ drills) | **0**: last acknowledged write survived |
| CPU alarm under load | OK → ALARM at 70 % → email; OK again after the load stopped |
| `terraform plan` after all drills | `No changes` |

## Layout

```
week-12/
├── versions.tf  variables.tf  outputs.tf
├── network.tf      VPC module, gateway endpoints, security groups
├── data.tf         DynamoDB table + seed items from the CSV
├── iam.tf          execution role, least-privilege task role
├── alb.tf          ALB, blue/green target groups, prod :80 + test :8080 listeners
├── ecs.tf          cluster (Container Insights), task definition, blue + green services
├── monitoring.tf   SNS, CPU + 5xx alarms, dashboard (jsonencode)
├── cicd.tf         scoped blue/green policy on the Week 10 OIDC role
├── scripts/        bluegreen-deploy.sh, rollback.sh, az-failure-drill.sh, probe.py, lib.sh
├── runbooks/       blue/green + rollback, AZ failure (RTO/RPO)
└── evidence/       logs, probe CSVs and dashboard PNGs from the drills
```

## Setup (from scratch)

Prerequisites: Terraform ≥ 1.6, AWS CLI v2, Docker, `jq`. Credentials for account
**374186048566**; the provider refuses any other account (`allowed_account_ids`).
Region is **us-east-2**.

```bash
aws sts get-caller-identity          # must say 374186048566
```

**1. The ECR repo `property-api` already exists.** Terraform only reads it
through a data source. The first apply needs an image to be in it already.
On an M-series Mac the build **must** use `--platform linux/amd64`; without it,
Fargate tasks exit with code 255.

```bash
ECR=374186048566.dkr.ecr.us-east-2.amazonaws.com
V=$(git rev-parse --short HEAD)
aws ecr get-login-password --region us-east-2 | docker login --username AWS --password-stdin $ECR
docker build --platform linux/amd64 --build-arg APP_VERSION=$V -t $ECR/property-api:$V propertylite
docker push $ECR/property-api:$V
```

**2. Variables.** `terraform.tfvars` is gitignored.

```bash
cd week-12
cp terraform.tfvars.example terraform.tfvars   # set image_tag=$V and alert_email
```

**3. Apply.**

```bash
terraform init
terraform plan -out=tfplan
terraform apply tfplan
```

Confirm the SNS subscription email that AWS sends.

**4. Verify.**

```bash
URL=$(terraform output -raw prod_url)
curl $URL/health                       # {"status": "ok", "version": "<sha>"}
curl $URL/properties
curl "$URL/properties?city=sacramento"
curl $URL/properties/R100235
```

Real output: [evidence/curl-prod.txt](evidence/curl-prod.txt).

## Deploying and rolling back

- **Deploy:** push to `main` with changes in `propertylite/`, `week-12/scripts/` or
  the workflow. Watch with `gh run watch`. The pipeline is in
  [`.github/workflows/deploy.yml`](../.github/workflows/deploy.yml). It assumes the
  Week 10 OIDC role, and Terraform adds only the extra permissions blue/green needs.
- **Roll back:** `bash scripts/rollback.sh`.
- Full procedure and measurements: [runbooks/blue-green-deploy-and-rollback.md](runbooks/blue-green-deploy-and-rollback.md).

After the first apply, Terraform deliberately **does not own** the listener
weights, the services' task-definition revision or their desired count
(`ignore_changes`). The pipeline owns those. Re-running `terraform apply` never
undoes a deploy.

## Drills

```bash
python3 scripts/probe.py http://$(terraform output -raw alb_dns_name) /tmp/probe.csv &   # user's view
bash scripts/az-failure-drill.sh stop  us-east-2a    # phase 1: kill the tasks
bash scripts/az-failure-drill.sh block us-east-2a    # phase 2: make the AZ unreachable
kill %1; python3 scripts/probe.py --summary /tmp/probe.csv
```

The drill restores the NACL and the service subnets itself; `terraform plan` shows
`No changes` afterwards. RTO/RPO write-up: [runbooks/az-failure.md](runbooks/az-failure.md).

## Monitoring

Dashboard `propertylite-prod` (`terraform output dashboard_url`):
CPU and memory per colour, healthy targets per colour, running tasks
(Container Insights), ALB requests/5xx, p50/p95 latency, DynamoDB reads, alarm status.

![CPU](evidence/dashboard-cpu.png)
![Healthy targets](evidence/dashboard-healthy-targets.png)
![Requests](evidence/dashboard-requests.png)
![Running tasks](evidence/dashboard-running-tasks.png)

The CPU alarm uses metric math, `MAX(blue CPU, green CPU)`, so it keeps working
after every cutover. A 7-minute `hey -c 60` load test against `/properties`
pushed it to ALARM at 01:17Z and the email went out. It returned to OK at 01:21Z.
**Capacity data point:** 2 × 0.25 vCPU saturate at about 156 req/s on
`/properties` (avg 384 ms). Target-tracking autoscaling is the obvious next step.

## Teardown

```bash
cd week-12
terraform destroy
```

The ECR repo and its images are untouched, because it's a data source. Then confirm nothing billable is left:

```bash
aws ec2 describe-nat-gateways --filter Name=state,Values=pending,available --query 'NatGateways[].NatGatewayId'
aws elbv2 describe-load-balancers --query 'LoadBalancers[].LoadBalancerName'
aws ec2 describe-addresses --query 'Addresses[].PublicIp'
aws ecs list-clusters
aws dynamodb list-tables
```

**Teardown on 2026-12-17:** `Destroy complete! Resources: 52 destroyed.` in
**3 min 04 s**. The sweep above returned nothing. NAT `nat-0d0b513b7c127f62b` is
`deleted`; no ALBs, target groups, Elastic IPs or stray ENIs; only the default
VPC is left. Removed by hand afterwards (outside Terraform's state): task-definition
revisions 2–6 registered by CI/scripts (deregistered) and the `drill-broken-health` image.

> After teardown, a push that touches `propertylite/` or `week-12/scripts/`
> runs the deploy workflow, which **will fail** (no ALB to find) until the
> environment is applied again.

### Cost of this run (estimate, us-east-2 on-demand prices)

Resources were alive for **2 h 13 min** (apply start 23:21Z → destroy end 01:35Z).

| Item | Estimate |
|---|---|
| NAT gateway: $0.045/h + data processing | ~$0.13 |
| ALB: $0.0225/h + LCUs (load test) | ~$0.07 |
| Fargate: ~5.6 task-hours × 0.25 vCPU / 0.5 GB | ~$0.07 |
| Public IPv4: NAT EIP + 2 ALB IPs at $0.005/h | ~$0.03 |
| CloudWatch (logs, Container Insights, alarms), DynamoDB on-demand + PITR | ~$0.04 |
| **Total** | **≈ $0.35** |

The NAT gateway is the biggest line, as in every week. Left running, this
environment would cost about **$80/month** (NAT $33 + ALB $16 + 2 tasks $18 +
IPv4 $11 + monitoring). The new sha-tagged images stay in ECR at about $0.05/month.
Check Cost Explorer the next day for the real figure.

## Changes from the handbook

- Region **us-east-2**, not us-east-1.
- DynamoDB instead of RDS. The Week 4 table had been deleted, so it is
  created and seeded here instead of imported.
- Blue/green uses two ECS services + weighted ALB forwarding instead of
  CodeDeploy, so Terraform, the pipeline and the drills all speak the same
  primitives (weights, target groups).
- The Flask dev server was replaced by gunicorn (2 workers), and the container runs as a non-root user.
- Week 11's `training-dashboard`, `high-cpu-property-api` alarm and `training-alerts`
  topic were left alone; this environment has its own `propertylite-prod-*` versions.

## Still to do by hand (handbook checklist)

- [x] 10-minute screen walkthrough: https://youtu.be/l3bGBOpqYd8 (script: [runbooks/walkthrough-script.md](runbooks/walkthrough-script.md))
- ~~SAA-C03 practice exam scores + weak-domain notes.~~ Skipped: not taking the exam.
- [x] Billing dashboard screenshot after teardown (2026-12-17):
  [cost summary](evidence/billing-cost-summary.png) shows month-to-date **$0.37**, forecast $0.51;
  [credits](evidence/billing-credits.png) shows $118.96 of $119.33 remaining. All of it came out of credits.
