#!/bin/bash
# Run once per account before `terraform apply`: creates the empty data bucket
# that Terraform then configures (Learner Lab blocks the aws_s3_bucket resource).
set -euo pipefail
PREFIX=${PREFIX:-ci-ayan-kassen-6280}
export AWS_DEFAULT_REGION=${AWS_REGION:-us-east-1}
ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
BUCKET="$PREFIX-data-$ACCOUNT"
if aws s3api head-bucket --bucket "$BUCKET" 2>/dev/null; then
  echo "bucket $BUCKET exists"
else
  aws s3api create-bucket --bucket "$BUCKET"
  aws s3api put-public-access-block --bucket "$BUCKET" --public-access-block-configuration \
    BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
  aws s3api put-bucket-tagging --bucket "$BUCKET" --tagging "TagSet=[{Key=Project,Value=$PREFIX}]"
  echo "created $BUCKET"
fi
