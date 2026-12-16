#!/usr/bin/env bash
# Roll prod back to the previous colour (the one with weight 0 on :80).
# If that colour was scaled to 0 after the last deploy, it is scaled back up
# with the task definition it still has (= the previous version) and must pass
# ALB health checks before any traffic moves.
DIR="$(cd "$(dirname "$0")" && pwd)"
source "$DIR/lib.sh"

discover
BAD=$(live_color)
GOOD=$(other "$BAD")
T0=$(now)
log "rolling back: $BAD -> $GOOD"

RUNNING=$(healthy_count "$GOOD")
if [ "$RUNNING" -lt "$DESIRED" ]; then
  log "$GOOD has $RUNNING healthy targets; scaling up (cold standby)"
  scale "$GOOD" "$DESIRED"
  aws ecs wait services-stable --cluster "$CLUSTER" --services "$SVC_PREFIX-$GOOD"
  wait_healthy "$GOOD" "$DESIRED" 300 || { log "ROLLBACK FAILED: $GOOD never became healthy; traffic left on $BAD"; exit 1; }
else
  log "$GOOD already has $RUNNING healthy targets (warm standby)"
fi

# Image tag == commit sha == the version /health reports.
GOOD_TD=$(aws ecs describe-services --cluster "$CLUSTER" --services "$SVC_PREFIX-$GOOD" --query 'services[0].taskDefinition' --output text)
GOOD_VERSION=$(aws ecs describe-task-definition --task-definition "$GOOD_TD" --query 'taskDefinition.containerDefinitions[0].image' --output text | sed 's/.*://')

T_FLIP=$(now)
if [ "$GOOD" = blue ]; then set_weights 100 0; else set_weights 0 100; fi
# Wait for the ALB to propagate the new weights before removing anything.
wait_serving "http://$ALB_DNS" "$GOOD_VERSION" 90 || { log "ROLLBACK NOT CONFIRMED: $BAD left running"; exit 1; }
T_DONE=$(now)
log "prod now serves version $GOOD_VERSION from $GOOD"
point_test_listener "$BAD"
if [ "${SCALE_DOWN_BAD:-true}" = true ]; then scale "$BAD" 0; fi
python3 -c "print(f'TIMING total={$T_DONE-$T0:.0f}s traffic_flip={$T_DONE-$T_FLIP:.1f}s')" >&2
