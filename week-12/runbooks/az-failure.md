# Runbook — Availability Zone failure (DR)

**Scope:** PropertyLite prod, us-east-2, live colour runs 2 Fargate tasks (one per AZ)
behind an internet-facing ALB, data in DynamoDB `Properties`.

## Measured RTO / RPO (drill on 2026-12-17, us-east-2a failed)

| | Task loss in one AZ (phase 1) | AZ unreachable (phase 2) |
|---|---|---|
| How it was simulated | `ecs stop-task` on every task in 2a | deny-all NACL on 2a's private subnet + stop its task |
| User-facing outage (RTO, service) | **0 s**. 2b kept serving. 1 isolated client timeout 68 s later, same background rate as when nothing was happening | **9.6 s** window, **4 failed requests** (timeouts), only those routed to the dead target before deregistration |
| Capacity back to 2/2 healthy, no operator action | **82 s** (ECS replaced the task in 2a) | **Did not happen**: 1/2 for the full 180 s observation window |
| Capacity back to 2/2 after the runbook action below | n/a | **45 s** after the action (228 s after the failure, including 180 s of deliberate waiting) |
| RPO | **0**: marker item written right before the failure was present afterwards; full-table digest unchanged | **0**, same check |

Evidence: [`evidence/drill-D1-az-stop-tasks.log`](../evidence/drill-D1-az-stop-tasks.log),
[`evidence/drill-D2-az-blocked.log`](../evidence/drill-D2-az-blocked.log),
[`evidence/probe-az-drill.csv`](../evidence/probe-az-drill.csv), produced by
[`scripts/az-failure-drill.sh`](../scripts/az-failure-drill.sh).

**Why RPO is 0:** the app is read-only and DynamoDB is a regional service that
replicates every write across three AZs before it acknowledges it. Losing one AZ
loses no acknowledged write. For *logical* damage (bad write, deleted item),
PITR is enabled, so the table can be restored to any second in the last 35 days. That
restore was not drilled here.

**Why the phase-2 service outage was short:** the ALB has cross-zone load
balancing, so once the 2a target is gone, all traffic goes to 2b. In a real outage
nothing stops the task for you. The ALB health check (2 failures × 10 s) is what
removes the target, so expect up to ~20–30 s of errors for the share of requests
routed to 2a. That is an estimate, not a measurement.

## What actually happens without an operator (observed)

After the 2a task died, ECS started a replacement **in 2a again**: Fargate
spreads tasks across the service's subnets. The replacement sat in `PENDING`
pulling the image for 3 min 38 s, because no traffic could leave the subnet. It
never failed, so ECS never retried in another AZ
([`evidence/drill-D2-stuck-task.json`](../evidence/drill-D2-stuck-task.json)).
**The service runs at half capacity until a human acts.**

## Runbook

1. **Detect.** `propertylite-prod-alb-5xx` alarm, or the dashboard: *Healthy
   targets per colour* drops to 1 and *Running tasks* stays below 2.
   Check the [AWS Health Dashboard](https://health.aws.amazon.com/health/home) for an AZ event.
2. **Confirm which AZ.**
   ```bash
   aws ecs list-tasks --cluster propertylite-prod --service-name propertylite-<live> --query taskArns --output text \
     | xargs aws ecs describe-tasks --cluster propertylite-prod --tasks \
       --query 'tasks[].[availabilityZone,lastStatus,stoppedReason]' --output table
   ```
3. **Pin the live service to the surviving AZ** (this took 45 s to full capacity):
   ```bash
   aws ecs update-service --cluster propertylite-prod --service propertylite-<live> \
     --network-configuration "awsvpcConfiguration={subnets=[<surviving-private-subnet>],securityGroups=[<tasks-sg>],assignPublicIp=DISABLED}"
   ```
   `terraform output private_subnets_by_az` gives the subnet IDs.
4. **Optional:** raise `--desired-count` to 3–4 if one AZ now has to carry peak load.
5. **When the AZ recovers**, run `terraform plan`. It shows the subnet list as drift.
   Run `terraform apply` (or the same `update-service` with both subnets).
   `availability_zone_rebalancing = ENABLED` spreads the tasks back over both AZs.
6. **Re-run the drill** after any change to networking: `bash scripts/az-failure-drill.sh block us-east-2a`.

## Known gap: single NAT gateway

The NAT gateway is in us-east-2a. The drill blocked only 2a's **private**
subnet, so the NAT kept working. In a real 2a outage the NAT goes too, and then:

- running tasks in 2b **keep serving**, because DynamoDB is reached through the gateway
  endpoint, not the NAT;
- **but step 3 would fail.** New tasks in 2b can't reach the ECR API (image
  manifest and auth) or CloudWatch Logs, so they couldn't start. Image layers
  come from S3 through the gateway endpoint, but the ECR API calls go through the NAT.

Fix, pick one:
- `one_nat_gateway_per_az = true`: about +$33/month in us-east-2.
- interface endpoints for `ecr.api`, `ecr.dkr` and `logs` in both AZs: about $44/month.

For a production system, the NAT per AZ is the simpler choice. For this capstone I
documented the gap instead of paying for it.
