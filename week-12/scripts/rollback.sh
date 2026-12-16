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

T_FLIP=$(now)
if [ "$GOOD" = blue ]; then set_weights 100 0; else set_weights 0 100; fi
sleep 2
V=$(health_version "http://$ALB_DNS")
T_DONE=$(now)
log "prod now serves version $V from $GOOD"
point_test_listener "$BAD"
[ "${SCALE_DOWN_BAD:-true}" = true ] && scale "$BAD" 0
python3 -c "print(f'TIMING total={$T_DONE-$T0:.0f}s traffic_flip={$T_DONE-$T_FLIP:.1f}s')" >&2
