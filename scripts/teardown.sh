#!/bin/bash
# Full teardown: terraform destroy, then empty and delete the bootstrap bucket
# (all object versions), then list anything still tagged with the prefix.
set -euo pipefail
PREFIX=${PREFIX:-ci-ayan-kassen-6280}
export AWS_DEFAULT_REGION=${AWS_REGION:-us-east-1}
ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
BUCKET="$PREFIX-data-$ACCOUNT"
(cd "$(dirname "$0")/../infra" && terraform destroy -auto-approve)
if aws s3api head-bucket --bucket "$BUCKET" 2>/dev/null; then
  python3 - "$BUCKET" <<'PY'
import sys, boto3
b = boto3.resource("s3").Bucket(sys.argv[1])
b.object_versions.delete()
b.delete()
print("deleted bucket", sys.argv[1])
PY
fi
echo "Resources still tagged Project=$PREFIX:"
aws resourcegroupstaggingapi get-resources --tag-filters "Key=Project,Values=$PREFIX" \
  --query 'ResourceTagMappingList[].ResourceARN' --output text
