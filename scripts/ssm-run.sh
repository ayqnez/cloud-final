#!/bin/bash
# Run a command on the k3s server through SSM Run Command and fail if it fails.
# Used by CI (deploy, rollback) and by hand. There is no public SSH or public
# Kubernetes API: SSM is the only way in.
#   scripts/ssm-run.sh "/usr/local/bin/club-deploy.sh --rollback"
#   scripts/ssm-run.sh --deploy <image> <sha>   (installs the bundle's script first)
set -euo pipefail
PREFIX=${PREFIX:-ci-ayan-kassen-6280}
export AWS_DEFAULT_REGION=${AWS_REGION:-us-east-1}

INSTANCE=$(aws ec2 describe-instances \
  --filters "Name=tag:Project,Values=$PREFIX" "Name=tag:Role,Values=k3s-server" "Name=instance-state-name,Values=running" \
  --query 'Reservations[0].Instances[0].InstanceId' --output text)
[ "$INSTANCE" != "None" ] || { echo "k3s server not running" >&2; exit 1; }

if [ "$1" = "--deploy" ]; then
  set -- "B=\$(grep ^BUCKET= /etc/club/cluster.env | cut -d= -f2-) && aws s3 cp --only-show-errors s3://\$B/deploy/$3/club-deploy.sh /usr/local/bin/club-deploy.sh && chmod 0750 /usr/local/bin/club-deploy.sh && /usr/local/bin/club-deploy.sh $2 $3"
fi

CMD_ID=$(aws ssm send-command --instance-ids "$INSTANCE" --document-name AWS-RunShellScript \
  --comment "club-events $(git rev-parse --short HEAD 2>/dev/null || echo manual)" \
  --parameters "commands=[\"$1\"],executionTimeout=[\"900\"]" \
  --query Command.CommandId --output text)
echo "SSM command $CMD_ID on $INSTANCE"

while true; do
  STATUS=$(aws ssm get-command-invocation --command-id "$CMD_ID" --instance-id "$INSTANCE" --query Status --output text 2>/dev/null || echo Pending)
  case "$STATUS" in
    Pending|InProgress|Delayed) sleep 5 ;;
    *) break ;;
  esac
done
aws ssm get-command-invocation --command-id "$CMD_ID" --instance-id "$INSTANCE" \
  --query '[StandardOutputContent, StandardErrorContent]' --output text
echo "status: $STATUS"
[ "$STATUS" = "Success" ]
