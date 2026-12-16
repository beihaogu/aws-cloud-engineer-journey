# Shared helpers for the blue/green and DR scripts. Source, don't execute.
# Everything is discovered by name, so CI needs no Terraform state.
set -euo pipefail
export AWS_PAGER=""
export AWS_REGION="${AWS_REGION:-us-east-2}"

CLUSTER="${CLUSTER:-propertylite-prod}"
ALB_NAME="${ALB_NAME:-propertylite-prod-alb}"
TG_PREFIX="${TG_PREFIX:-propertylite-prod}"
SVC_PREFIX="${SVC_PREFIX:-propertylite}"
DESIRED="${DESIRED:-2}"

log() { echo "[$(date -u +%H:%M:%S)] $*" >&2; }
now() { python3 -c 'import time; print(f"{time.time():.1f}")'; }

discover() {
  ALB_ARN=$(aws elbv2 describe-load-balancers --names "$ALB_NAME" --query 'LoadBalancers[0].LoadBalancerArn' --output text)
  ALB_DNS=$(aws elbv2 describe-load-balancers --names "$ALB_NAME" --query 'LoadBalancers[0].DNSName' --output text)
  PROD_LISTENER=$(aws elbv2 describe-listeners --load-balancer-arn "$ALB_ARN" --query 'Listeners[?Port==`80`].ListenerArn' --output text)
  TEST_LISTENER=$(aws elbv2 describe-listeners --load-balancer-arn "$ALB_ARN" --query 'Listeners[?Port==`8080`].ListenerArn' --output text)
  TG_BLUE=$(aws elbv2 describe-target-groups --names "$TG_PREFIX-blue" --query 'TargetGroups[0].TargetGroupArn' --output text)
  TG_GREEN=$(aws elbv2 describe-target-groups --names "$TG_PREFIX-green" --query 'TargetGroups[0].TargetGroupArn' --output text)
}

tg_of() { if [ "$1" = blue ]; then echo "$TG_BLUE"; else echo "$TG_GREEN"; fi; }
other() { if [ "$1" = blue ]; then echo green; else echo blue; fi; }

# The live colour is the target group with the highest weight on the prod listener.
live_color() {
  local live_tg
  live_tg=$(aws elbv2 describe-listeners --listener-arns "$PROD_LISTENER" \
    --query 'Listeners[0].DefaultActions[0].ForwardConfig.TargetGroups | sort_by(@, &Weight) | [-1].TargetGroupArn' --output text)
  if [ "$live_tg" = "$TG_BLUE" ]; then echo blue; else echo green; fi
}

set_weights() { # set_weights <blue_weight> <green_weight>
  aws elbv2 modify-listener --listener-arn "$PROD_LISTENER" --default-actions \
    "[{\"Type\":\"forward\",\"ForwardConfig\":{\"TargetGroups\":[{\"TargetGroupArn\":\"$TG_BLUE\",\"Weight\":$1},{\"TargetGroupArn\":\"$TG_GREEN\",\"Weight\":$2}]}}]" >/dev/null
  log "prod listener weights: blue=$1 green=$2"
}

point_test_listener() { # point_test_listener <colour>
  aws elbv2 modify-listener --listener-arn "$TEST_LISTENER" \
    --default-actions "Type=forward,TargetGroupArn=$(tg_of "$1")" >/dev/null
  log "test listener (:8080) -> $1"
}

healthy_count() {
  aws elbv2 describe-target-health --target-group-arn "$(tg_of "$1")" \
    --query 'length(TargetHealthDescriptions[?TargetHealth.State==`healthy`])' --output text
}

wait_healthy() { # wait_healthy <colour> <count> <timeout_s>
  local deadline=$(( $(date +%s) + $3 )) n
  while :; do
    n=$(healthy_count "$1")
    [ "$n" -ge "$2" ] && { log "$1: $n healthy targets"; return 0; }
    [ "$(date +%s)" -ge "$deadline" ] && { log "$1: only $n/$2 healthy after $3 s"; return 1; }
    sleep 5
  done
}

scale() { # scale <colour> <count>
  aws ecs update-service --cluster "$CLUSTER" --service "$SVC_PREFIX-$1" --desired-count "$2" >/dev/null
  log "$SVC_PREFIX-$1 desired count -> $2"
}

health_version() { # health_version <url>
  curl -fsS --max-time 5 "$1/health" 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin)["version"])' 2>/dev/null
}
