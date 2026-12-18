# Week 12 Walkthrough 录屏脚本（10 分钟）

这份脚本可以边看边念：每一步写了**点哪里 / 跑什么**、一段中文解释（帮你理解，不用念），
以及一段可以直接念的**英文台词**（🎙️）。

- 总时长约 10 分钟，演示的东西全部是现场真跑的。
- **最慢的是 CI 部署**：从 push 到上线大约 5 分钟。所以开场就 push，讲架构的时候让它在后台跑。
- 环境现在是 destroy 状态。录之前要 `terraform apply`，录完 `terraform destroy`。整套开着大约 40 分钟，花 $0.10 左右。

---

## 第 0 部分：录制前准备（不录，约 15 分钟）

### 0.1 把环境拉起来

ECR 里已经有 `b50880b` 镜像，不用重新 build。

```bash
cd ~/aws-cloud-engineer-journey/week-12
aws sts get-caller-identity          # Account 必须是 374186048566
sed -i '' 's/^image_tag .*/image_tag   = "b50880b"/' terraform.tfvars
terraform apply                      # 看到 Plan: 52 to add 后输入 yes，约 4 分钟
```

apply 完以后：

1. **去邮箱点 SNS 确认邮件。** 主题是 "AWS Notification - Subscription Confirmation"，topic 是重新建的，所以要再点一次。
2. **确认服务正常：**
   ```bash
   curl $(terraform output -raw prod_url)/health
   # 应该看到 {"status": "ok", "version": "b50880b"}
   ```

### 0.2 准备要 push 的改动（先别 commit）

在 `/health` 的返回里加一个 `"env": "prod"`。这样新版本上线时，终端里能直接看到 JSON 变了，不只是版本号变了。

```bash
cd ~/aws-cloud-engineer-journey
sed -i '' 's/{"status": "ok", "version": APP_VERSION}/{"status": "ok", "version": APP_VERSION, "env": "prod"}/' propertylite/app.py
git diff propertylite/app.py         # 确认只改了这一行
```

### 0.3 摆好屏幕

建议三个窗口：

| 位置 | 窗口 | 用途 |
|---|---|---|
| 左上 | **终端 A** | 每 0.5 秒打一次 `/health`，全程开着，观众能看到版本切换 |
| 左下 | **终端 B** | 跑所有命令 |
| 右边 | **浏览器** | 先开好下面 5 个标签页 |

**终端 A**（开着就不用管了）：

```bash
cd ~/aws-cloud-engineer-journey/week-12
URL=$(terraform output -raw prod_url)
while true; do echo "$(date +%T) $(curl -s -m 3 $URL/health)"; sleep 0.5; done
```

**终端 B**（后台跑 probe，最后用它统计失败请求数）：

```bash
cd ~/aws-cloud-engineer-journey/week-12
python3 scripts/probe.py $(terraform output -raw prod_url) /tmp/demo.csv &
```

**浏览器 5 个标签页**（按顺序开好）：

1. 架构图：https://github.com/beihaogu/aws-cloud-engineer-journey/blob/main/week-12/architecture.md
2. GitHub Actions：https://github.com/beihaogu/aws-cloud-engineer-journey/actions
3. ECS 服务列表：https://us-east-2.console.aws.amazon.com/ecs/v2/clusters/propertylite-prod/services?region=us-east-2
4. CloudWatch dashboard：https://us-east-2.console.aws.amazon.com/cloudwatch/home?region=us-east-2#dashboards/dashboard/propertylite-prod
   （也可以在 `week-12/` 目录里跑 `terraform output dashboard_url`）
5. AZ 故障 runbook：https://github.com/beihaogu/aws-cloud-engineer-journey/blob/main/week-12/runbooks/az-failure.md

编辑器（VS Code 等）里先打开这三个文件：`week-12/ecs.tf`、`week-12/iam.tf`、`week-12/alb.tf`。

### 0.4 开录前最后检查

- [ ] 终端 A 一直在刷 `"version": "b50880b"`，没有空行或报错
- [ ] ECS 页面上 `propertylite-blue` 是 2/2 running，`propertylite-green` 是 0/0
- [ ] SNS 确认邮件已经点过
- [ ] 关掉通知（勿扰模式），字体放大到录屏能看清

---

## 场景 1：开场（0:00–0:40）

**画面：** 浏览器标签 1（架构图）。

🎙️

> Hi, this is my Week 12 capstone: PropertyLite in production. I consolidated Weeks 1 to 11 into one environment, all defined in Terraform. My two depth items are blue/green deployment with rollback, and an AZ-failure drill with measured RTO and RPO. Everything here is live. A deploy takes about five minutes, so I'll start one now.

---

## 场景 2：push 改动，启动 CI（0:40–1:10）

**跑什么：** 终端 B：

```bash
cd ~/aws-cloud-engineer-journey
git commit -am "demo: add env field to /health"
git push
```

然后切到浏览器标签 2（GitHub Actions），刷新，能看到新的 run 在转圈。

**中文：** 证明 "push 到 main 是代码进生产的唯一途径"。镜像 tag = commit sha，`/health` 返回的版本号也是这个 sha。

🎙️

> I'm adding an "env" field to the health endpoint and pushing to main. That's the only way code reaches production. CI builds the image, tags it with the commit SHA, and runs a blue/green deploy. The health endpoint returns that SHA, so we'll see exactly when it goes live.

---

## 场景 3：讲架构（1:10–3:30）

### 3a. 架构图（1:10–2:00）

**点哪里：** 标签 1，滚到 Mermaid 图，用鼠标从上往下指：用户 → ALB → 两个 AZ 的 task → DynamoDB。

**中文：** task 在 private 子网，没有公网 IP，只收 ALB 的流量。blue/green 各有一个 target group，同一时间只有一个在线。DynamoDB 走免费的 gateway endpoint，不经过 NAT。只有一个 NAT（省钱），风险在场景 7 讲。

🎙️

> Users only reach the load balancer. The app runs on ECS Fargate in private subnets across two AZs, with no public IPs. There are two copies of the service, blue and green, and only one is live at a time. Data is in DynamoDB, reached through a free gateway endpoint. There's a single NAT gateway to save cost. I'll come back to that.

### 3b. Terraform 代码（2:00–3:30）

**点哪里：** 编辑器，每个文件只指一处：

| 时间 | 文件 | 指着哪里 |
|---|---|---|
| 2:00 | `iam.tf` | `Action = ["dynamodb:GetItem", "dynamodb:Scan"]` |
| 2:30 | `alb.tf` | `weight = 100` / `weight = 0` |
| 3:00 | `ecs.tf` | `ignore_changes = [task_definition, desired_count]` |

**中文：**
- **iam.tf：** task role（应用自己的权限）只能对一张表做两个读操作，就是 least privilege。
- **alb.tf：** 部署 = 改这两个权重。8080 端口的测试监听器永远指向空闲颜色。
- **ecs.tf：** 第一次之后权重和版本归 CI 管，否则下次 `terraform apply` 会把部署改回去。

🎙️

> *(iam.tf)* The task role can call exactly two actions, GetItem and Scan, on one table. Those are the only calls the app makes. No writes.
>
> *(alb.tf)* The production listener forwards by weight: blue 100, green 0. A deployment is just changing these numbers. A test listener on port 8080 always points at the idle colour, so new code is tested before customers see it.
>
> *(ecs.tf)* And ignore_changes: after the first apply, weights and versions belong to the pipeline. Otherwise the next terraform apply would undo the deploy.

---

## 场景 4：看 blue/green 部署（3:30–5:45）

**点哪里：** 标签 2 → 正在跑的 run → `deploy` job → 展开 **"Blue/green deploy"** 这一步。旁边开着终端 A。

**日志顺序（从 push 算的大约时间）：**

| 日志 | 意思 | 时间 |
|---|---|---|
| `live=blue ... idle=green` | 新版本部署到空闲的 green | ~0:45 |
| `green: 2 healthy targets` | 新 task 自己过了健康检查（最慢，约 3 分钟） | ~3:50 |
| `smoke test OK` | 8080 端口验证版本号和 DynamoDB | ~3:50 |
| `blue=90 green=10` | 10% canary | ~3:50 |
| `blue=0 green=100` | 全切 | ~4:25 |
| `(10 in a row)` | 确认生产真在跑新版本，然后 blue 缩到 0 | ~4:40 |

**等待时不用一直说话**，安静几秒、指着日志就行。

**终端 A：** 先零星出现带 `"env": "prod"` 的新 JSON（canary），然后全部变新。不应该有报错。

🎙️

> The script found blue is live, so the new version goes to green. Production is still a hundred percent on blue.

*（等 green 健康时念）*

> Before it gets any traffic, the new version must pass on its own: ECS stable, ALB health checks, and a smoke test through the test listener. If anything fails, production is never touched. I tested that with a broken image. It got zero production requests.

*（看到 90/10、0/100 时念）*

> Green passed, so ten percent moved over as a canary. You can see the new field in the terminal. Now it's at a hundred percent. One lesson: weight changes take twelve to sixteen seconds to spread across the load balancer. My first script checked too early and rolled back a healthy deploy. Now it waits for ten correct answers in a row. And there were zero failed requests.

---

## 场景 5：回滚（5:45–7:00）

**前提：** 场景 4 的日志已经出现 `DONE: green is live`。

**跑什么：** 终端 B：

```bash
cd ~/aws-cloud-engineer-journey/week-12
bash scripts/rollback.sh
```

**会看到：** 约 45 秒后 `blue: 2 healthy targets`，再约 20 秒 `serves b50880b (10 in a row)`，总共约 70 秒。终端 A 的 JSON 变回旧的（没有 `"env"`）。

**中文：** 冷回滚：旧颜色已经缩到 0，要先起来、过健康检查，再切回流量，实测 71 秒。旧版本一直开着的热回滚只要 21 秒，代价是两倍 task 费用。

🎙️

> Now let's say that release was bad. One command rolls it back. Blue was scaled to zero, so it starts again and must pass health checks before it gets traffic.

*（等待时）*

> This cold rollback took about seventy seconds in my drills. With the old version kept running, it's about twenty. That's speed versus cost.

*（切回后）*

> And we're back on the old version, with no errors.

---

## 场景 6：AZ 故障演练（7:00–8:50）

**跑什么：** 终端 B：

```bash
bash scripts/az-failure-drill.sh stop us-east-2a
```

**同时点：** 标签 3（ECS）→ `propertylite-blue` → **Tasks**，手动刷新能看到 task 被停、新的在启动。

**会看到：** `tasks before: us-east-2a:1 us-east-2b:1` → `healthy=1` → 约 80 秒后 `healthy=2` → `RPO 0: ... present, table digest unchanged`。

> ⚠️ 如果 `tasks before` 显示两个 task 都在同一个 AZ，Ctrl-C，改成停那个 AZ（比如 `stop us-east-2b`）。

**中文：**
- **RTO** 分两个：用户感受到的中断（0 秒，2b 一直在服务），恢复满容量（约 80 秒）。
- **RPO** 的测法：故障前写一条"标记"数据，故障后检查它还在、整表哈希没变，所以是 0。DynamoDB 每次写入都先同步到三个 AZ 才确认。

🎙️

> Second depth item: I'll simulate losing us-east-2a by stopping every task there. First the script writes a marker to DynamoDB, to measure data loss.

*（停掉之后）*

> The 2a task is gone, but the terminal keeps answering. The load balancer sends everything to 2b. Users see no outage.

*（恢复后）*

> ECS replaced it in about eighty seconds. And the marker survived, so RPO is zero. DynamoDB copies every write to three zones.

---

## 场景 7：更真实的 AZ 故障（讲结论，不现场跑）（8:50–9:30）

**点哪里：** 标签 5（az-failure.md），停在最上面的表格。

**中文：** 用 NACL 把 2a 子网"断网"更像真实故障。用户只受影响约 10 秒。但 ECS 不会自己恢复：补位 task 又被放回 2a，卡住不报错。人工把 service 固定到 2b 后，45 秒恢复。另外 NAT 只有一个，在 2a，真出事时 2b 也起不了新 task。

🎙️

> I also cut 2a off the network completely. Users saw about ten seconds of errors. But ECS didn't heal on its own: it kept retrying in the dead zone. Pinning the service to 2b fixed it in forty-five seconds. And the single NAT is a real gap. One per zone would fix it.

---

## 场景 8：监控与收尾（9:30–10:00）

**点哪里：** 标签 4（CloudWatch dashboard），指 **"Healthy targets per colour"**。然后终端 B：

```bash
kill %1
python3 scripts/probe.py --summary /tmp/demo.csv
```

**中文：** CloudWatch 指标有 1–3 分钟延迟，最后几分钟可能还没显示，正常。用 probe 的统计收尾：总请求数和失败数。

🎙️

> The dashboard and alarms are in Terraform too. *(跑完 summary)* A probe hit production four times a second during this whole video. *(念 requests 和 non_200 的数字)* All the code and runbooks are in the repo. Thanks for watching.

---

## 录完之后（不录）

1. **先停掉终端 A 的循环**（Ctrl-C）。
2. **destroy：**
   ```bash
   cd ~/aws-cloud-engineer-journey/week-12
   terraform destroy                    # 输入 yes，约 3 分钟
   ```
3. **确认没有收费的资源残留**（每条都应该是空的）：
   ```bash
   aws ec2 describe-nat-gateways --filter Name=state,Values=pending,available --query 'NatGateways[].NatGatewayId'
   aws elbv2 describe-load-balancers --query 'LoadBalancers[].LoadBalancerName'
   aws ec2 describe-addresses --query 'Addresses[].PublicIp'
   aws ecs list-clusters
   ```
4. **把视频链接填进 `week-12/README.md`** 末尾的清单，然后 commit、push。只改 README 不会触发部署。

> 注意：录屏时 push 的 `"env": "prod"` 改动会留在 main 上，回滚只是让生产暂时跑旧版本，反正马上 destroy，不用管。
> 但 destroy 之后，任何改了 `propertylite/` 或 `week-12/scripts/` 的 push 都会让 CI 失败（找不到 ALB），这是预期的。

---

## 出状况怎么办

| 状况 | 怎么处理 | 可以说 |
|---|---|---|
| CI 日志出现 `ABORT` | 别慌，这是安全网在工作。看 ABORT 后面写的原因，生产没受影响（终端 A 还是旧版本） | "This is the safety net doing its job: the new version failed a gate, so production was never touched." |
| 讲完架构 CI 还没到切流量 | 念场景 4 的 "while we wait" 段落 | |
| 终端 A 偶尔有一行空的或超时 | 正常，之前演练里出现过，是本地网络抖动，ALB 那边是 0 个 5xx | "That's a client-side timeout from my laptop. The load balancer recorded no errors." |
| rollback 超过 2 分钟没完成 | 可能是 blue 的 task 起得慢，等一下；ECS 页面看 Tasks 状态 | |
| AZ 演练时两个 task 在同一个 AZ | Ctrl-C，改用另一个 AZ 名字重跑 | |
| dashboard 没有最近几分钟的数据 | 正常，CloudWatch 有 1–3 分钟延迟 | "CloudWatch metrics lag by a minute or two." |

---

## 可能被问到的问题（理解用）

**Q：数据库丢了怎么办？**（handbook 验收标准里的三个场景之一，你没有演练它）
表开了 **PITR（时间点恢复）**，可以恢复到过去 35 天内任意一秒的状态，恢复出来的是一张新表，再把应用指过去。
> "The table has point-in-time recovery enabled, so I can restore it to any second in the last thirty-five days. The restore creates a new table, and I'd point the app at it. I didn't drill that one; it would be my next drill."

**Q：为什么不用 CodeDeploy 做 blue/green？**
两个 ECS service + ALB 加权转发，Terraform、CI 脚本和演练用的是同一套东西（权重和 target group），更容易看懂、也更容易测。CodeDeploy 是更"标准"的做法，下一步可以换。
> "Two services and a weighted listener keep everything in primitives I can see and test: weights and target groups. CodeDeploy would be the more managed option."

**Q：为什么只有一个 NAT？**
省钱（每个 NAT 每月约 $33）。代价是 NAT 所在的 AZ 挂掉时，另一个 AZ 起不了新 task。场景 7 讲过。

**Q：execution role 和 task role 有什么区别？**
execution role 是 ECS 平台用的：拉镜像、写日志。task role 是你的应用代码用的：这里是读 DynamoDB。最小权限要管的是 task role。

**Q：RTO 和 RPO 分别是什么？**
- **RTO**（Recovery Time Objective）：多久能恢复服务。这里用户感受到的中断是 0 秒（停 task）或 9.6 秒（断网）；恢复满容量是 82 秒，或人工操作后 45 秒。
- **RPO**（Recovery Point Objective）：最多丢多少数据。这里是 0。
