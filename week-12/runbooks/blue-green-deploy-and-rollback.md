# Runbook — Blue/green deploy and rollback

**Normal path:** push to `main` (changes under `propertylite/`, `week-12/scripts/`
or the workflow). [`.github/workflows/deploy.yml`](../../.github/workflows/deploy.yml)
builds `linux/amd64` with `APP_VERSION=<short sha>`, pushes
`property-api:<sha>` (+ `latest`), then runs
[`scripts/bluegreen-deploy.sh`](../scripts/bluegreen-deploy.sh). A push to main
is the only way code reaches production.

## What the deploy script does

| # | Step | Gate (abort = prod untouched, idle scaled to 0) |
|---|---|---|
| 1 | Find the live colour (highest weight on :80); idle = the other | |
| 2 | Register a task-definition revision = live revision with only the image swapped | |
| 3 | Point the :8080 test listener at idle; scale idle to 2 with the new revision | |
| 4 | `ecs wait services-stable` and the PRIMARY deployment is the new revision with `rolloutState = COMPLETED` | Circuit breaker rolled back → abort |
| 5 | Both new targets `healthy` in the idle target group (ALB health check `/health`, 2 × 10 s) | 300 s timeout → abort |
| 6 | Smoke test through the ALB on :8080: `/health` version == sha, `/properties` non-empty | Mismatch → abort |
| 7 | Prod weights idle 10 / live 90; wait until prod really serves the new sha once; hold 30 s | Lost health → weights back, abort |
| 8 | Prod weights 100 / 0; wait until prod serves the new sha **10 times in a row** (90 s timeout) | Not settled → weights back, wait for old sha, then abort |
| 9 | Test listener → old colour; old colour scaled to 0 (or kept with `KEEP_OLD=true`) | |

## Rollback

```bash
cd week-12 && bash scripts/rollback.sh
```

It finds the colour with weight 0. If that colour has 0 tasks (the default
after a deploy), it scales it to 2 with the task definition it still has (the
previous version) and waits for ALB health. Only then does it flip the weights.
It waits until prod serves the previous sha 10× in a row before scaling down the
bad colour. The previous version is read from the image tag of the good colour's
task definition (tag == sha == `/health` version).

If you want rollback to be instant, deploy with `KEEP_OLD=true`. The old colour then stays
running as warm standby. That costs twice the tasks until you scale it down.

## Measured (2026-12-16/17, probe = 4 req/s on `:80/health` from a laptop)

| Drill | Result | Time |
|---|---|---|
| CI run #2 — real push, `97984e1 → f0db5f4` | Success. Idle green healthy on its own in 3 m 06 s, 41 s mixed-version canary window, **0 failed requests during the cutover** (5 817 probes; 1 client-side timeout 5 min later with 0 ALB 5xx in that minute) | total **252 s**, cutover **61 s** |
| CI run #3 — real push, `97984e1 → b50880b`, **during a 156 req/s load test** (unplanned: the commit touched `week-12/scripts/`, which is in the workflow's `paths` filter) | Success. Both tasks were at ~100 % CPU; `hey` recorded **65 605 requests, 100 % HTTP 200** across the cutover ([evidence/ci-run3-under-load.log](../evidence/ci-run3-under-load.log), [evidence/loadtest-hey.txt](../evidence/loadtest-hey.txt)) | total **261 s**, cutover **71 s** |
| A — bad version (`/health` returns 500) | ECS circuit breaker rolled the idle colour back; script aborted at step 4. **Broken target group received 0 requests**; prod stayed 100 % on `f0db5f4` | detected and aborted in **5 m 43 s** |
| B — cold rollback (`f0db5f4 → 97984e1`, old colour at 0 tasks) | 47 s to start 2 tasks + pass health, then flip | **71 s** total |
| C — warm rollback (old colour kept running) | Flip only | **21 s** total |
| Rollback drills (B + C) | 1 254 probes, **0 HTTP errors** (2 client-side timeouts, no ALB 5xx) | |

**ALB weight propagation**, measured from the `modify-listener` call to the
last response served by the previous target group: **13.0 s, 16.5 s, 11.9 s,
12.2 s**. Each rollback number above is mostly this propagation.

## Lesson learned: CI run #1 cancelled a healthy deploy

The first version of the script checked prod 10 times over ~11 s right after
setting the weights to 100/0. Weight changes are **eventually consistent across
ALB nodes**, so prod still served the old sha, and the script "rolled back" a
healthy deploy ([evidence/ci-run1-false-abort.log](../evidence/ci-run1-false-abort.log)).
Users saw 0 failed requests out of 493, but only because the 15 s deregistration delay outlasted
the ~12 s propagation of the rollback. The margin was 3 s.

Fix: after every weight change, `wait_serving` requires N consecutive hits on
the expected version (90 s timeout) before the script judges the result or
scales anything down.

## Known limitations

- `HTTPCode_ELB_5XX_Count` can't be split by listener. While the idle colour has
  0 tasks, anyone hitting the public **:8080** test listener (internet scanners) gets a
  503 that counts toward the 5xx alarm. This was observed 9 times during the drills, never
  on :80. Fix options: restrict :8080 to known CIDRs (GitHub runner ranges are
  large), or alarm on per-target-group metrics instead.
- Database schema changes are not covered. Both colours read the same table, so
  every change must be backward compatible (expand → migrate → contract).
