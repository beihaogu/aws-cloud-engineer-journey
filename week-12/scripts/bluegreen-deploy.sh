#!/usr/bin/env bash
# Blue/green deploy: start the new version in the idle colour, prove it healthy
# on its own (ECS steady state + ALB target health + smoke test via the :8080
# test listener), then shift prod traffic with weighted forwarding.
# Prod traffic is never touched unless every check passes.
#
#   bluegreen-deploy.sh <image-uri> <expected-version>
#
# Env: CANARY_SECONDS (default 30, 0 = straight 0->100), KEEP_OLD=true to leave
# the old colour running for instant rollback (default: scale it to 0).
DIR="$(cd "$(dirname "$0")" && pwd)"
source "$DIR/lib.sh"

IMAGE="$1"
VERSION="$2"
CANARY_SECONDS="${CANARY_SECONDS:-30}"
KEEP_OLD="${KEEP_OLD:-false}"

discover
LIVE=$(live_color)
IDLE=$(other "$LIVE")
T0=$(now)
LIVE_VERSION=$(health_version "http://$ALB_DNS" || echo unknown)
log "live=$LIVE ($LIVE_VERSION) idle=$IDLE -> deploying $IMAGE (version $VERSION) to $IDLE"

# Before cutover: prod was never touched, just drop the idle colour.
abort() {
  log "ABORT: $1. Prod listener untouched (100% $LIVE). Scaling $IDLE back to 0."
  scale "$IDLE" 0
  exit 1
}

# After (partial) cutover: put traffic back, wait until prod really serves the
# old version again, and only then remove the new tasks.
abort_after_cutover() {
  log "ABORT after cutover: $1. Rolling traffic back to $LIVE."
  w 0 100
  wait_serving "http://$ALB_DNS" "$LIVE_VERSION" 90 || log "WARNING: rollback not confirmed; leaving $IDLE running"
  [ "$(health_version "http://$ALB_DNS" || true)" = "$LIVE_VERSION" ] && scale "$IDLE" 0
  exit 1
}

# 1. New task definition revision = live revision with only the image swapped.
TD_JSON=$(mktemp)
LIVE_TD=$(aws ecs describe-services --cluster "$CLUSTER" --services "$SVC_PREFIX-$LIVE" --query 'services[0].taskDefinition' --output text)
aws ecs describe-task-definition --task-definition "$LIVE_TD" --query taskDefinition \
  | jq --arg img "$IMAGE" '.containerDefinitions[0].image = $img
      | {family, taskRoleArn, executionRoleArn, networkMode, containerDefinitions,
         requiresCompatibilities, cpu, memory, runtimePlatform}' > "$TD_JSON"
NEW_TD=$(aws ecs register-task-definition --cli-input-json "file://$TD_JSON" --query taskDefinition.taskDefinitionArn --output text)
log "registered $NEW_TD"

# 2. Start it in the idle colour; the test listener points there.
point_test_listener "$IDLE"
aws ecs update-service --cluster "$CLUSTER" --service "$SVC_PREFIX-$IDLE" \
  --task-definition "$NEW_TD" --desired-count "$DESIRED" >/dev/null
log "$SVC_PREFIX-$IDLE -> $DESIRED x $(basename "$NEW_TD")"

# 3a. ECS steady state, and the circuit breaker did not roll it back.
aws ecs wait services-stable --cluster "$CLUSTER" --services "$SVC_PREFIX-$IDLE" || abort "service never became stable"
STATE=$(aws ecs describe-services --cluster "$CLUSTER" --services "$SVC_PREFIX-$IDLE" \
  --query 'services[0].deployments[?status==`PRIMARY`]|[0].[taskDefinition,rolloutState]' --output text)
[ "$STATE" = "$NEW_TD	COMPLETED" ] || abort "rollout state: $STATE"

# 3b. ALB health checks pass for every new task.
wait_healthy "$IDLE" "$DESIRED" 300 || abort "targets not healthy"

# 3c. Smoke test through the real ALB, before any user sees it.
GOT=$(health_version "http://$ALB_DNS:8080") || abort "test listener /health failed"
[ "$GOT" = "$VERSION" ] || abort "test listener serves version '$GOT', expected '$VERSION'"
curl -fsS --max-time 5 "http://$ALB_DNS:8080/properties" | jq -e 'length > 0' >/dev/null || abort "/properties smoke test failed"
log "smoke test OK: $IDLE serves $GOT and reads DynamoDB"

# 4. Cut over (optionally via a canary step).
w() { if [ "$IDLE" = blue ]; then set_weights "$1" "$2"; else set_weights "$2" "$1"; fi; } # w <idle%> <live%>
T_CUT=$(now)
if [ "$CANARY_SECONDS" -gt 0 ]; then
  w 10 90
  # The canary only starts once the new weights have propagated (first hit on the new version).
  wait_serving "http://$ALB_DNS" "$VERSION" 90 1 || abort_after_cutover "canary weights never took effect"
  sleep "$CANARY_SECONDS"
  [ "$(healthy_count "$IDLE")" -ge "$DESIRED" ] || abort_after_cutover "idle lost health during canary"
fi
w 100 0

# 5. Verify prod settles on the new version (allowing for ALB propagation);
#    otherwise put the traffic back.
wait_serving "http://$ALB_DNS" "$VERSION" 90 || abort_after_cutover "prod did not settle on $VERSION"
T_DONE=$(now)

# 6. Old colour becomes the standby target of the test listener.
point_test_listener "$LIVE"
if [ "$KEEP_OLD" != true ]; then scale "$LIVE" 0; fi

python3 -c "print(f'TIMING total={$T_DONE-$T0:.0f}s cutover={$T_DONE-$T_CUT:.0f}s')" >&2
log "DONE: $IDLE is live with $VERSION; rollback = scripts/rollback.sh"
