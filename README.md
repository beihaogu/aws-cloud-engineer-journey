# AWS Cloud Engineer Journey

# Week 1 — Cloud Fundamentals & Account Setup

**Root user** is the identity created with the AWS account itself. It has
unrestricted access to everything, including billing and account closure, and
its permissions cannot be limited by policy. Because of that, root should only
be used for the handful of tasks that require it (enabling MFA, setting up
billing) and never for daily work.

**IAM users** are identities created inside the account. Each one only has the
permissions explicitly attached to it through policies, so a compromised IAM
user is a bounded problem, while a compromised root user is a total one. For
this program I created an admin IAM user for all console and CLI work and
authenticate the CLI with that user's access key, not root credentials.

The **Shared Responsibility Model** splits security between AWS and the
customer. AWS is responsible for security of the cloud: the physical data
centers, hardware, hypervisor, and managed-service infrastructure. The customer
is responsible for security in the cloud: IAM configuration, security groups,
data encryption, patching their own instances, and not leaking credentials.
Everything I misconfigure in this program is on my side of that line.

# Week 2 — IAM & Security Foundations

## Lab 2.1 — Least-privilege S3 uploader policy

**Policy:** [`policies/S3UploaderOnly-beihao.json`](policies/S3UploaderOnly-beihao.json)

**What it allows:** `s3:PutObject` and `s3:GetObject`, and only on objects
inside `my-training-bucket-beihao`. Nothing else — no listing buckets, no
deleting objects, no access to any other bucket or service.

**Why it is scoped this way:** the only job of `s3-test-user` is to upload
and read back files in one bucket. Granting it `s3:*` or `AmazonS3FullAccess`
would let a leaked key list, read and delete every bucket in the account.
Scoping the policy to exactly the two actions and the one resource it needs
means a compromised key is a bounded problem.

**Why the ARN ends in `/*`:** `arn:aws:s3:::bucket` and
`arn:aws:s3:::bucket/*` are two different resources. The first is the bucket
itself (used by `s3:ListBucket`); the second is the objects inside it (used by
`s3:GetObject` / `s3:PutObject`). Object-level actions on the bucket ARN
without `/*` would be denied — this is the root cause walked through in Debug
Lab 2.3.

**Verification:** `aws s3 ls --profile s3test` returns `AccessDenied`
(see `access-denied.png`). This is the expected result, not a bug: `ListAllMyBuckets`
is not in the policy, so IAM falls through to the implicit deny.

## Lab 2.2 — IAM Access Analyzer

The first attempt to create an analyzer failed with:

> `access-analyzer:CreateAnalyzer` ... *a service control policy explicitly
> denies the action* (see `access-analyzer-scp-denied.png`)

This account was created through AWS's new sign-up experience, which places
the account under an AWS-managed Organization with SCPs that restrict some
services. The session role (`AccountFullAccessRole`) has administrator-level
identity-based permissions, yet the request was still denied — a live example
of the evaluation order: **an explicit Deny at any layer (SCP, resource
policy, identity policy) always wins over any Allow.**

After activating advanced features (taking ownership of the management
account), the SCP no longer applied and the analyzer was created successfully.
It reports **0 active findings**, which is expected: the account contains no
resources shared with external principals.

## Concepts

- **Users / groups / roles.** A user is a long-lived identity with its own
  credentials; a group is a container that attaches policies to many users at
  once; a role is an identity with no permanent credentials that is *assumed*
  temporarily by a user, service or external account.
- **Identity-based vs resource-based policies.** Identity-based policies
  attach to a user/group/role and say what *it* can do. Resource-based
  policies (bucket policies, trust policies) attach to the resource and say
  *who* can act on it.
- **Managed vs inline.** Managed policies are standalone objects that can be
  attached to many identities and versioned; inline policies live inside one
  identity and die with it. `S3UploaderOnly-beihao` is a customer-managed
  policy.
- **Evaluation logic.** Default is implicit deny. An explicit Allow in an
  applicable policy grants access — unless any explicit Deny applies anywhere
  in the chain (SCP → resource policy → permissions boundary → identity
  policy), in which case the request is denied regardless.

# Week 3 — Runbook: Deploying PropertyLite to EC2

Region: us-east-2 (account is pinned here; handbook uses us-east-1).

## 1. Launch the instance

EC2 → Launch instance, with:

- **Name:** `property-api-01`
- **AMI:** Amazon Linux 2023 (free-tier eligible)
- **Instance type:** `t3.micro`
- **Key pair:** created `training-key` (RSA, `.pem`), moved to `~/.ssh/` and
  `chmod 400` so SSH will accept it. AWS keeps only the public key; the `.pem`
  is the private half and cannot be re-downloaded.
- **Security group:** two inbound rules —
  - SSH, port 22, source = My IP
  - Custom TCP, port 8080, source = 0.0.0.0/0 (PropertyLite listens on 8080,
    not 80)
- **User data:** the bootstrap script in `user-data.sh` (see below)

## 2. Bootstrap script (user data)

EC2 runs user data once, as root, on first boot. The script installs Python
and Flask, writes `app.py` and the sample CSV to `/opt/property-api/`, and
starts the app in the background with `nohup`, logging to
`/var/log/property-api.log`. Nothing is installed by hand — the instance is
self-contained from the moment it boots, which is what makes the same script
reusable in a launch template (Week 6).

## 3. Verify from the laptop

Waited ~3 minutes for status checks to pass, then from my machine:

```bash
curl http://<public-ip>:8080/health
# {"status":"ok"}

curl http://<public-ip>:8080/properties/R100234
# {"L_City":"Sacramento","L_Keyword2":"3", ...}
```

Screenshot: `curl-responses.png`.

Why this works: the app binds to `0.0.0.0:8080`, the security group allows
8080 from anywhere, and the instance has a public IPv4. Remove any one of the
three and the request times out.

## 4. SSH in

```bash
ssh -i ~/.ssh/training-key.pem ec2-user@<public-ip>
cat /var/log/property-api.log
```

Confirmed Flask was serving on 8080 and the two curl requests appeared in the
log.

## 5. EBS snapshot (Lab 3.2)

EC2 → Volumes → selected the instance's 8 GB root volume → Create snapshot.
Status reached **completed** within a couple of minutes
(`snapshot-completed.png`).

A snapshot is a point-in-time copy of the volume stored in S3. Creating a new
volume from it would give a disk identical to this one at the moment the
snapshot was taken — the same mechanism used for backup/restore in Week 12.

## 6. Cleanup

- Terminated `property-api-01` (Terminate, not Stop — a stopped instance still
  bills for its volume)
- Confirmed the root volume was deleted with the instance
- Deleted the snapshot

## Terms

- **EC2** — a virtual machine.
- **EBS volume** — a network-attached disk; the instance's root disk is one.
- **Snapshot** — a backup of a volume at one point in time.
- **Security group** — the instance's stateful firewall (inbound rules only
  needed; replies are allowed automatically).
- **User data** — a script EC2 runs as root on first boot.


# Week 4 — Storage & Databases

Region: us-east-2.

## Lab 4.1 — S3 + lifecycle
Created `my-training-bucket-beihao`, uploaded a file, added a rule moving
all objects to Glacier Flexible Retrieval after 30 days
(`lifecycle-rule.png`).

Also used this bucket to re-test the Week 2 least-privilege user. The first
`aws s3 cp --profile s3test` failed with AccessDenied: the policy's Resource
still contained the literal placeholder `my-training-bucket-<beihao>/*`
from copying the handbook template. Fixed the ARN, and PutObject succeeded
while ListBuckets is still denied — the policy now behaves exactly as
intended. A single wrong character in an ARN is a silent full deny.

## Lab 4.2 — RDS MySQL
Created `training-db` (MySQL 8.0, free tier, not publicly accessible).
Because the instance has no public endpoint, I launched a `db-client` EC2
instance in the same VPC, added an inbound rule on the RDS security group
allowing 3306 from the EC2 instance's security group (the Debug 4.4 fix),
and connected from there with the mysql client.

`rets_property.sql` was not distributed yet, so I created the
`rets_property` table by hand with the Week 0 sample rows and ran the
aggregate query (`rds-query.png`). The PII-drop and ID-remap steps will be
applied when the real export is provided. Deleted the instance after the
lab.

## Lab 4.3 — DynamoDB
Created the `Properties` table with `L_ListingID` as the partition key
(on-demand billing), put one item, and read it back with `get-item`
(`dynamodb-get-item.png`). Deleted the table after the lab.

## Decision guide
See [`decision-guide.md`](decision-guide.md).

# Week 5 — VPC & Bastion Host

Region: us-east-2. Diagram: `vpc-diagram.png`. Proof: `bastion-hop.png`.

## What was built (Lab 5.1)
`training-vpc` (10.0.0.0/16) via the "VPC and more" wizard: 2 AZs, 2 public
subnets, 2 private subnets, one Internet Gateway, one NAT Gateway in a single
AZ (cost), and two route tables:

- **public route table** — `0.0.0.0/0 → igw`, associated with both public subnets
- **private route table** — `0.0.0.0/0 → nat`, associated with both private subnets

"Public" and "private" are not properties of a subnet; they are consequences
of which route table it is associated with and whether instances get a public
IP.

## Bastion pattern (Lab 5.2)
- `bastion` — t3.micro in public-subnet-1, public IP, SG `bastion-sg`
  allowing SSH only from my IP.
- `private-box` — t3.micro in private-subnet-1, **no public IP**, SG
  `private-sg` allowing SSH only from `bastion-sg` (a security-group
  reference, not an IP).

Used SSH agent forwarding so the private key never left my laptop:

```bash
ssh-add ~/.ssh/training-key.pem
ssh -A ec2-user@<bastion-public-ip>
ssh ec2-user@10.0.132.0        # from inside the bastion
```

## Traffic path, laptop → private instance
1. Laptop → Internet → **Internet Gateway** (VPC edge)
2. IGW → bastion's public IP, allowed by `bastion-sg` (port 22, my IP only)
3. From the bastion, SSH to `10.0.132.0` over the VPC's internal network —
   same VPC, so no routing beyond the local `10.0.0.0/16` route is needed;
   allowed by `private-sg` because the source is `bastion-sg`
4. Replies return along the same path; security groups are stateful, so no
   outbound rules were needed

## Private instance → Internet (Debug 5.3 check)
`sudo dnf update -y` on `private-box` succeeded. Its route table sends
`0.0.0.0/0` to the NAT Gateway, which sits in the public subnet and has an
Elastic IP; the NAT forwards the request out through the IGW and maps the
reply back. The instance can reach the internet but nothing on the internet
can initiate a connection to it.

If this had failed, the first thing to check is the **Subnet associations**
tab of the private route table — a subnet that was never explicitly
associated falls back to the main route table, which has no NAT route.

## Cleanup
Terminated both instances, deleted the NAT Gateway, released its Elastic IP,
then deleted the VPC (which removed subnets and route tables). NAT Gateways
bill hourly whether used or not.

# Week 6 — ALB + Auto Scaling

Region: us-east-2. Instances placed in the default VPC's public subnets to
avoid NAT Gateway cost; in production they would sit in private subnets
behind the ALB as in the Week 5 layout.

## Setup (Lab 6.1)
- `alb-sg`: HTTP 80 from anywhere. `app-sg`: TCP 8080 from `alb-sg` only,
  SSH from my IP. The ALB is just another network peer — the instances
  never open 8080 to the internet.
- Launch template `property-api-template`: AL2023, t3.micro, `app-sg`,
  Week 3 user data.
- Target group `property-api-tg`: HTTP 8080, health check `/health`.
- ALB `property-api-alb`: internet-facing, listener 80 → target group.
- ASG `property-api-asg`: desired 2 / min 1 / max 4, target tracking on
  average CPU 50%.

`curl http://<alb-dns>/health` → `{"status":"ok"}` (`alb-curl.png`,
`targets-healthy.png`).

## What went wrong, and what the ALB did about it
Both targets came up **unhealthy** with no HTTP code — the health check
could not connect at all (`targets-unhealthy.png`). Working through it:

1. SSH into an instance: `curl localhost:8080/health` → connection refused.
   So not a security-group problem; the app itself was not listening.
2. `/var/log/cloud-init-output.log` showed Flask installed and the files
   written, so user data had run.
3. `cat /opt/property-api/app.py` → a single comment line. The
   `week-03/user-data.sh` I committed still had the handbook's placeholder
   `# ... (same app.py content from Week 0) ...` where the real code
   belongs. In Week 3 I had pasted the full file into the console by hand,
   so it worked there; the committed template was never exercised until the
   launch template used it.

While I was debugging, the ASG — with ELB health checks enabled — decided
one instance was unhealthy, terminated it, and launched a replacement
(`asg-replacement.png`). That is Lab 6.2's self-healing behaviour, seen
before I asked for it. Since the replacement used the same broken template
it would have looped, so I temporarily switched the ASG back to EC2-only
health checks, fixed `app.py` on both instances by hand, and the targets
went healthy.

Fix for the template: replace the placeholder with the actual `app.py`
contents in `user-data.sh`, publish a new launch template version, and
point the ASG at `Latest`.

Second lesson for the write-up: "unhealthy with no response code" means the
check never got a TCP connection — look at the instance and the security
group, not at the path.

## Lab 6.2 — scaling test
_To be completed after the template fix: terminate one instance, confirm
replacement within ~2 min; run `stress-ng --cpu 2 --timeout 300` on one
instance and capture CloudWatch CPU + ASG desired-capacity change
(`cloudwatch-scale-out.png`)._

## Cleanup
ASG → ALB → target group → launch template, in that order.


# Week 7 — Serverless & Event-Driven

Region: us-east-2.

## Lab 7.1 — API Gateway → Lambda → DynamoDB

Re-hosted PropertyLite's `GET /properties/<id>` without a server:

curl → API Gateway (HTTP API, route GET /properties/{id})
→ Lambda get-property (Python 3.12, lambda_function.py)
→ DynamoDB table Properties (get_item on L_ListingID)
→ JSON back through the same path


Same request, same response shape as the EC2 version from Week 3 — but
nothing is running between requests, and nothing is billed between requests.

**Permissions.** The function's execution role got one inline policy:
`dynamodb:GetItem` on `arn:aws:dynamodb:us-east-2:<account>:table/Properties`.
Not the managed `AmazonDynamoDBReadOnlyAccess` — that would let the function
read every table in the account. Same least-privilege rule as Week 2.

**Bug found (Debug 7.3 in practice).** The first curl returned
`{"message": "Internal Server Error"}`, which says nothing. CloudWatch Logs
for the function showed the real cause:

> TypeError: Object of type Decimal is not JSON serializable

boto3 returns DynamoDB numbers as `Decimal`, which `json.dumps` cannot
encode. The handbook's sample code has this bug. Fix: `json.dumps(item,
default=str)`. Lesson: for Lambda, the API response is never the diagnosis —
go to the logs first.

Verification: `curl-lambda.png`.

## Lab 7.2 — SQS with dead-letter queue

Created `property-dlq`, then `property-queue` with a redrive policy pointing
at the DLQ with `maxReceiveCount = 3`: a message received three times without
being deleted is moved to the DLQ instead of blocking the main queue forever.
Sent one message and received it back (`sqs-receive.png`); the MessageId
matched on both ends.

## Cleanup
Deleted the API, the Lambda function, both queues, and the DynamoDB table.

# Week 8 — Infrastructure as Code (Terraform)

Region: us-east-2. Terraform v1.17.2, installed from the `hashicorp/tap`
Homebrew tap (Terraform left Homebrew core after its 2023 license change;
`brew install terraform` no longer works).

## What this does
`main.tf` rebuilds the Week 5 VPC — two AZs, two public and two private
subnets, one NAT Gateway, route tables — using the community
`terraform-aws-modules/vpc/aws` module. In Week 5 that was ~20 minutes of
console clicks and a cleanup checklist; here it is one file and two commands.

## The three commands
- `terraform init` — downloads the AWS provider and the VPC module into
  `.terraform/`. Run once per directory (and again if providers/modules
  change).
- `terraform plan` — compares what the files describe against what the
  state file says exists, and prints exactly what it would create, change
  or destroy. Nothing is touched. Read every line before `apply` — this is
  the safety check. (`terraform-plan.png`)
- `terraform apply` — runs the plan for real after a typed `yes`, then
  records every resource it created in `terraform.tfstate`.
  (`terraform-apply.png`, `vpc-console.png`)
- `terraform destroy` — reads the state and deletes everything it owns, in
  dependency order. The NAT Gateway, Elastic IP and subnets that had to be
  removed by hand in Week 5 go away in one command. (`terraform-destroy.png`)

## How Terraform authenticates
It uses the same credential chain as the AWS CLI — environment variables,
then `~/.aws/credentials`. The access key from Week 1 is what every API
call is signed with, so Terraform has exactly the permissions of that IAM
user. The `.pem` key pair is unrelated: it only authenticates SSH sessions
to instances, not API calls.

## Why state matters
`terraform.tfstate` is Terraform's record of what it has built and the
real-world IDs behind each resource. Without it, `plan` cannot tell a
missing resource from one it never created. It also contains every
attribute of every resource — including secrets like database passwords —
so `*.tfstate*` and `.terraform/` are in `.gitignore`.

**Drift (Debug Lab 8.2):** if a managed resource is changed or deleted in
the console, state and reality disagree. `terraform plan` will then try to
recreate or "fix" it, sometimes failing on limits or conflicts. Recovery is
`terraform import` (bring an existing resource under management) or
`terraform state rm` (forget one that is really gone). Rule: once Terraform
owns a resource, the console is read-only for it.

# Week 9 — Containers & Orchestration

Containerized PropertyLite, pushed the image to ECR, and deployed it on ECS Fargate with Terraform. Same `app.py` as Week 0/3, but there is no server for me to manage anymore.

## How the pieces fit

| Piece | What it is | Week 6 equivalent |
|---|---|---|
| Image (in ECR) | The packaged app: Python + Flask + `app.py` + the CSV | AMI |
| Task definition | A spec for running the container: image, CPU/memory, port, IAM role, logging. Runs nothing by itself | Launch template |
| Task | One running container started from the task definition | EC2 instance |
| Service | Keeps the desired number of tasks running and replaces any that stop | Auto Scaling Group |
| Cluster | Logical grouping for the service and its tasks | — |

Flow:

```
app.py --docker build--> image --docker push--> ECR
                                                 |
terraform apply --> VPC + SG + IAM role          | pull
                    + cluster                    v
                    + task definition  --> service --> task <-- curl :8080/health
```

Terraform creates the task definition and the service. It does not create the task: the service sees "desired 1, running 0" and starts one from the task definition. That is why `terraform state list` has no task in it.

ECR is to Docker what GitHub is to git: I build locally, `docker push` to ECR, and ECS pulls from there. My laptop is not involved once the image is pushed.

## What I ran

Build and push (region is `us-east-2`):

```bash
cd propertylite
docker build --platform linux/amd64 -t property-api .

ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
ECR=$ACCOUNT_ID.dkr.ecr.us-east-2.amazonaws.com

aws ecr create-repository --repository-name property-api
aws ecr get-login-password | docker login --username AWS --password-stdin $ECR
docker tag property-api:latest $ECR/property-api:latest
docker push $ECR/property-api:latest
```

Deploy:

```bash
cd week-09
terraform init
terraform plan
terraform apply
```

Verify:

```bash
aws ecs wait services-stable --cluster training-cluster --services property-api-service

TASK_ARN=$(aws ecs list-tasks --cluster training-cluster --query "taskArns[0]" --output text)
ENI_ID=$(aws ecs describe-tasks --cluster training-cluster --tasks $TASK_ARN \
  --query "tasks[0].attachments[0].details[?name=='networkInterfaceId'].value" --output text)
PUBLIC_IP=$(aws ec2 describe-network-interfaces --network-interface-ids $ENI_ID \
  --query "NetworkInterfaces[0].Association.PublicIp" --output text)
curl http://$PUBLIC_IP:8080/health
```

Result: `{"status":"ok"}`. The task needs about a minute after `apply` to go from provisioning to running, so the first check can look stuck.

## Changes from the handbook

- **`--platform linux/amd64` on build.** My Mac is Apple Silicon, so the default build is arm64, while Fargate runs x86_64 by default. An arm64 image fails on start with `exec format error`.
- **Added a security group.** The handbook's service has no `security_groups`, so it falls back to the VPC default group, which does not allow inbound 8080. I added one that allows 8080 in and all traffic out.
- **Added `awslogs` logging.** The handbook's task definition has no log configuration, so there would be nothing in CloudWatch Logs to debug with. Logs go to `/ecs/property-api`.
- **No NAT gateway or private subnets.** The task runs in a public subnet with `assign_public_ip = true`, so NAT is not needed and costs money.
- **`us-east-2` instead of `us-east-1`**, and the account ID comes from `aws_caller_identity` instead of being hardcoded.

## Cleanup

```bash
terraform destroy
aws ecr delete-repository --repository-name property-api --force
```

## Files

- `Dockerfile` — copy of `propertylite/Dockerfile`
- `main.tf` — VPC, security group, log group, IAM role, cluster, task definition, service
- `task-definition.json` — exported with `aws ecs describe-task-definition`
- `screenshots/running-task.png` — the task in RUNNING state in the ECS console
- `screenshots/curl-health.png` — the live `curl` response