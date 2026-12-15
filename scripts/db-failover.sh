#!/bin/bash
# PostgreSQL failover: fence the current primary, promote the streaming
# replica, repoint db-primary.<prefix>.internal and restart the app pods so
# they reconnect at once. Prints a timestamp for every step.
#
# Afterwards: set db_primary_node to the promoted node in terraform.tfvars and
# rebuild the old primary as the new replica:
#   terraform apply -replace='module.database.aws_instance.pg["<old>"]'
set -euo pipefail
PREFIX=${PREFIX:-ci-ayan-kassen-6280}
export AWS_DEFAULT_REGION=${AWS_REGION:-us-east-1}
ZONE="$PREFIX.internal"
ts() { date -u +%H:%M:%S; }

ZONE_ID=$(aws route53 list-hosted-zones-by-name --dns-name "$ZONE" --query 'HostedZones[0].Id' --output text)
OLD_IP=$(aws route53 list-resource-record-sets --hosted-zone-id "$ZONE_ID" \
  --query "ResourceRecordSets[?Name=='db-primary.$ZONE.'].ResourceRecords[0].Value" --output text)
read -r OLD_ID < <(aws ec2 describe-instances --filters "Name=private-ip-address,Values=$OLD_IP" \
  --query 'Reservations[0].Instances[0].InstanceId' --output text)
read -r NEW_ID NEW_IP < <(aws ec2 describe-instances \
  --filters "Name=tag:Project,Values=$PREFIX" "Name=tag:Role,Values=postgres" "Name=instance-state-name,Values=running" \
  --query "Reservations[].Instances[?PrivateIpAddress!='$OLD_IP'][].[InstanceId,PrivateIpAddress]" --output text)
echo "$(ts) old primary $OLD_ID ($OLD_IP) -> promote $NEW_ID ($NEW_IP)"

ssm() { # instance command -> waits, prints output, fails on error
  local id; id=$(aws ssm send-command --instance-ids "$1" --document-name AWS-RunShellScript \
    --parameters "commands=[\"$2\"]" --query Command.CommandId --output text)
  until aws ssm get-command-invocation --command-id "$id" --instance-id "$1" --query Status --output text 2>/dev/null \
    | grep -qE 'Success|Failed|TimedOut|Cancelled'; do sleep 2; done
  aws ssm get-command-invocation --command-id "$id" --instance-id "$1" --query StandardOutputContent --output text
}

# 1. Fence: make sure the old primary can never accept writes again.
STATE=$(aws ec2 describe-instances --instance-ids "$OLD_ID" --query 'Reservations[0].Instances[0].State.Name' --output text)
if [ "$STATE" = "running" ]; then
  aws ec2 stop-instances --instance-ids "$OLD_ID" >/dev/null
  echo "$(ts) fenced: stopping $OLD_ID"
else
  echo "$(ts) old primary already $STATE"
fi

# 2. Promote the replica.
ssm "$NEW_ID" "sudo -u postgres psql -tAc 'select pg_promote(true, 60)'; sudo -u postgres psql -tAc 'select pg_is_in_recovery()'"
echo "$(ts) promoted $NEW_ID"

# 3. Repoint DNS (TTL 30 s).
aws route53 change-resource-record-sets --hosted-zone-id "$ZONE_ID" --change-batch "{\"Changes\":[
  {\"Action\":\"UPSERT\",\"ResourceRecordSet\":{\"Name\":\"db-primary.$ZONE\",\"Type\":\"A\",\"TTL\":30,\"ResourceRecords\":[{\"Value\":\"$NEW_IP\"}]}},
  {\"Action\":\"UPSERT\",\"ResourceRecordSet\":{\"Name\":\"db-replica.$ZONE\",\"Type\":\"A\",\"TTL\":30,\"ResourceRecords\":[{\"Value\":\"$OLD_IP\"}]}}]}" >/dev/null
echo "$(ts) db-primary.$ZONE -> $NEW_IP"

# 4. Drop pooled connections: rolling restart of the app (zero downtime).
SRV=$(aws ec2 describe-instances --filters "Name=tag:Project,Values=$PREFIX" "Name=tag:Role,Values=k3s-server" "Name=instance-state-name,Values=running" \
  --query 'Reservations[0].Instances[0].InstanceId' --output text)
ssm "$SRV" "export KUBECONFIG=/etc/rancher/k3s/k3s.yaml; kubectl -n club-events rollout restart deploy/club-events; kubectl -n club-events rollout status deploy/club-events --timeout=180s"
echo "$(ts) app restarted against the new primary"
