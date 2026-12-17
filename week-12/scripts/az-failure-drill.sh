#!/usr/bin/env bash
# AZ-failure drill for the live colour. Run probe.py against :80 in parallel to
# measure what users see.
#
#   az-failure-drill.sh stop  [az]   Phase 1: stop every task in <az> (default us-east-2a)
#   az-failure-drill.sh block [az]   Phase 2: make <az>'s private subnet unreachable
#                                    (deny-all NACL), stop its tasks, wait, then
#                                    apply the runbook fix (service -> surviving AZ
#                                    only), then restore everything.
#
# Prints TIMING lines: seconds from the failure (t=0) to each recovery milestone.
DIR="$(cd "$(dirname "$0")" && pwd)"
source "$DIR/lib.sh"

MODE="${1:?stop|block}"
AZ="${2:-us-east-2a}"
OBSERVE_S="${OBSERVE_S:-180}" # phase 2: how long to watch ECS before the operator acts

discover
LIVE=$(live_color)
SVC="$SVC_PREFIX-$LIVE"
TABLE="${TABLE:-Properties}"

subnet_of() {
  aws ec2 describe-subnets --filters "Name=tag:Tier,Values=private" "Name=availability-zone,Values=$1" \
    "Name=tag:Name,Values=propertylite-prod-vpc-*" --query 'Subnets[0].SubnetId' --output text
}
BAD_SUBNET=$(subnet_of "$AZ")
GOOD_AZ=$(aws ec2 describe-subnets --filters "Name=tag:Tier,Values=private" "Name=tag:Name,Values=propertylite-prod-vpc-*" \
  --query "Subnets[?AvailabilityZone!='$AZ']|[0].AvailabilityZone" --output text)
GOOD_SUBNET=$(subnet_of "$GOOD_AZ")
VPC_ID=$(aws ec2 describe-subnets --subnet-ids "$BAD_SUBNET" --query 'Subnets[0].VpcId' --output text)

tasks_by_az() { # prints "us-east-2a:1 us-east-2b:1" for RUNNING tasks
  local arns
  arns=$(aws ecs list-tasks --cluster "$CLUSTER" --service-name "$SVC" --desired-status RUNNING --query taskArns --output text)
  [ -z "$arns" ] && { echo "none"; return; }
  # shellcheck disable=SC2086
  aws ecs describe-tasks --cluster "$CLUSTER" --tasks $arns \
    --query 'tasks[?lastStatus==`RUNNING`].availabilityZone' --output text | tr '\t' '\n' | sort | uniq -c | awk '{printf "%s:%s ", $2, $1}'
}
tasks_in_az() {
  local arns
  arns=$(aws ecs list-tasks --cluster "$CLUSTER" --service-name "$SVC" --desired-status RUNNING --query taskArns --output text)
  # shellcheck disable=SC2086
  [ -n "$arns" ] && aws ecs describe-tasks --cluster "$CLUSTER" --tasks $arns \
    --query "tasks[?availabilityZone=='$1'].taskArn" --output text
}
since() { python3 -c "print(f'{$(now)-$T0:.1f}')"; }

# ---- RPO setup: snapshot the data and make one last acknowledged write -----
data_digest() {
  aws dynamodb scan --table-name "$TABLE" --consistent-read --output json \
    | python3 -c 'import json,sys,hashlib; items=sorted(json.load(sys.stdin)["Items"], key=lambda i: i["L_ListingID"]["S"]); print(len(items), hashlib.sha256(json.dumps(items, sort_keys=True).encode()).hexdigest()[:16])'
}
MARKER="DRILL-$(date -u +%Y%m%dT%H%M%S)"
aws dynamodb put-item --table-name "$TABLE" --item "{\"L_ListingID\":{\"S\":\"$MARKER\"},\"L_City\":{\"S\":\"DrillMarker\"},\"written_at\":{\"S\":\"$(date -u +%FT%TZ)\"}}"
log "RPO marker written (acknowledged) just before failure: $MARKER"
DIGEST_BEFORE=$(data_digest)
log "data before: items+digest = $DIGEST_BEFORE"

log "live=$LIVE service=$SVC  failing AZ=$AZ ($BAD_SUBNET)  surviving AZ=$GOOD_AZ ($GOOD_SUBNET)"
log "tasks before: $(tasks_by_az) healthy=$(healthy_count "$LIVE")"

# ---- inject the failure ------------------------------------------------------
if [ "$MODE" = block ]; then
  DRILL_ACL=$(aws ec2 create-network-acl --vpc-id "$VPC_ID" \
    --tag-specifications 'ResourceType=network-acl,Tags=[{Key=Name,Value=az-drill-deny-all}]' \
    --query NetworkAcl.NetworkAclId --output text) # a new NACL denies everything
  ASSOC=$(aws ec2 describe-network-acls --filters "Name=association.subnet-id,Values=$BAD_SUBNET" \
    --query "NetworkAcls[0].Associations[?SubnetId=='$BAD_SUBNET'].[NetworkAclAssociationId,NetworkAclId]" --output text)
  ORIG_ACL=$(echo "$ASSOC" | awk '{print $2}')
  restore() {
    log "RESTORE: re-associating $BAD_SUBNET with $ORIG_ACL, deleting $DRILL_ACL"
    local cur
    cur=$(aws ec2 describe-network-acls --filters "Name=association.subnet-id,Values=$BAD_SUBNET" \
      --query "NetworkAcls[0].Associations[?SubnetId=='$BAD_SUBNET'].NetworkAclAssociationId" --output text)
    aws ec2 replace-network-acl-association --association-id "$cur" --network-acl-id "$ORIG_ACL" >/dev/null
    aws ec2 delete-network-acl --network-acl-id "$DRILL_ACL" || true
  }
  trap restore EXIT
fi

T0=$(now)
log "=== t=0 FAILURE INJECTED ($MODE $AZ) ==="
if [ "$MODE" = block ]; then
  aws ec2 replace-network-acl-association --association-id "$(echo "$ASSOC" | awk '{print $1}')" --network-acl-id "$DRILL_ACL" >/dev/null
  log "private subnet $BAD_SUBNET now behind deny-all NACL $DRILL_ACL"
fi
for t in $(tasks_in_az "$AZ"); do
  aws ecs stop-task --cluster "$CLUSTER" --task "$t" --reason "AZ failure drill ($AZ)" >/dev/null
  log "stopped $(basename "$t")"
done

# ---- watch recovery -----------------------------------------------------------
watch_until_recovered() { # watch_until_recovered <timeout_s> -> 0 when DESIRED healthy & RUNNING
  local deadline=$(( $(date +%s) + $1 )) h seen_drop=0 last=""
  while [ "$(date +%s)" -lt "$deadline" ]; do
    h=$(healthy_count "$LIVE")
    state="healthy=$h tasks=[$(tasks_by_az)]"
    [ "$state" != "$last" ] && log "t=$(since)s $state" && last="$state"
    [ "$h" -lt "$DESIRED" ] && seen_drop=1
    if [ "$seen_drop" = 1 ] && [ "$h" -ge "$DESIRED" ]; then return 0; fi
    sleep 2
  done
  return 1
}

if [ "$MODE" = stop ]; then
  watch_until_recovered 600 && echo "TIMING full_capacity_restored=$(since)s" >&2
else
  log "observing ECS without operator action for ${OBSERVE_S}s"
  if watch_until_recovered "$OBSERVE_S"; then
    echo "TIMING self_healed_without_operator=$(since)s" >&2
  else
    echo "TIMING not_self_healed_after=$(since)s (capacity: $(healthy_count "$LIVE")/$DESIRED healthy)" >&2
    T_ACT=$(now)
    log "RUNBOOK ACTION: pin $SVC to surviving subnet $GOOD_SUBNET ($GOOD_AZ)"
    SG=$(aws ecs describe-services --cluster "$CLUSTER" --services "$SVC" --query 'services[0].networkConfiguration.awsvpcConfiguration.securityGroups[0]' --output text)
    aws ecs update-service --cluster "$CLUSTER" --service "$SVC" \
      --network-configuration "awsvpcConfiguration={subnets=[$GOOD_SUBNET],securityGroups=[$SG],assignPublicIp=DISABLED}" >/dev/null
    for _ in $(seq 1 300); do # up to ~10 min
      [ "$(healthy_count "$LIVE")" -ge "$DESIRED" ] && ! tasks_by_az | grep -q "$AZ" && break
      sleep 2
    done
    log "tasks now: $(tasks_by_az) healthy=$(healthy_count "$LIVE")"
    python3 -c "print(f'TIMING full_capacity_after_operator_action={$(now)-$T_ACT:.1f}s full_capacity_after_failure={$(now)-$T0:.1f}s')" >&2
  fi
fi

# ---- RPO check -----------------------------------------------------------------
MARK=$(aws dynamodb get-item --table-name "$TABLE" --key "{\"L_ListingID\":{\"S\":\"$MARKER\"}}" --consistent-read --query 'Item.L_ListingID.S' --output text)
DIGEST_AFTER=$(data_digest)
log "data after:  items+digest = $DIGEST_AFTER (before: $DIGEST_BEFORE)"
if [ "$MARK" = "$MARKER" ] && [ "$DIGEST_AFTER" = "$DIGEST_BEFORE" ]; then
  echo "RPO 0: last acknowledged write ($MARKER) present, table digest unchanged" >&2
else
  echo "RPO CHECK FAILED: marker=$MARK digest_after=$DIGEST_AFTER" >&2
fi
aws dynamodb delete-item --table-name "$TABLE" --key "{\"L_ListingID\":{\"S\":\"$MARKER\"}}"

# ---- put the service back the way Terraform defines it -------------------------
if [ "$MODE" = block ]; then
  restore
  trap - EXIT
  SG=$(aws ecs describe-services --cluster "$CLUSTER" --services "$SVC" --query 'services[0].networkConfiguration.awsvpcConfiguration.securityGroups[0]' --output text)
  aws ecs update-service --cluster "$CLUSTER" --service "$SVC" \
    --network-configuration "awsvpcConfiguration={subnets=[$BAD_SUBNET,$GOOD_SUBNET],securityGroups=[$SG],assignPublicIp=DISABLED}" >/dev/null
  log "service subnets restored to both AZs; AZ rebalancing will spread tasks again"
fi
log "done. tasks: $(tasks_by_az)"
