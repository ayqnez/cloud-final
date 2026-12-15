# Object storage for attachments and DB backups, plus the container registry.

variable "prefix" {
  type = string
}

variable "backup_retention_days" {
  type = number
}

data "aws_caller_identity" "current" {}

# Learner Lab's service control policy denies s3:GetBucketObjectLockConfiguration,
# which the aws_s3_bucket resource always reads, so the empty bucket itself is
# created by scripts/bootstrap.sh (and removed by scripts/teardown.sh). Every
# setting on it - versioning, encryption, lifecycle, public access block,
# ownership and the TLS-only policy - is managed here. In a regular account
# this would be a plain aws_s3_bucket resource (see ADR-005).
data "aws_s3_bucket" "data" {
  bucket = "${var.prefix}-data-${data.aws_caller_identity.current.account_id}"
}

resource "aws_s3_bucket_ownership_controls" "data" {
  bucket = data.aws_s3_bucket.data.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_public_access_block" "data" {
  bucket                  = data.aws_s3_bucket.data.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_versioning" "data" {
  bucket = data.aws_s3_bucket.data.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "data" {
  bucket = data.aws_s3_bucket.data.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "aws:kms" # AWS-managed key aws/s3
    }
    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "data" {
  bucket = data.aws_s3_bucket.data.id

  rule {
    id     = "backups-retention"
    status = "Enabled"
    filter {
      prefix = "backups/"
    }
    expiration {
      days = var.backup_retention_days
    }
    noncurrent_version_expiration {
      noncurrent_days = 1
    }
  }

  rule {
    id     = "attachments-old-versions"
    status = "Enabled"
    filter {
      prefix = "items/"
    }
    noncurrent_version_expiration {
      noncurrent_days = 30
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 1
    }
  }

  rule {
    id     = "deploy-bundles"
    status = "Enabled"
    filter {
      prefix = "deploy/"
    }
    expiration {
      days = 30
    }
    noncurrent_version_expiration {
      noncurrent_days = 1
    }
  }
}

# Reject any request that is not TLS.
resource "aws_s3_bucket_policy" "tls_only" {
  bucket     = data.aws_s3_bucket.data.id
  depends_on = [aws_s3_bucket_public_access_block.data]
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "DenyInsecureTransport"
      Effect    = "Deny"
      Principal = "*"
      Action    = "s3:*"
      Resource  = [data.aws_s3_bucket.data.arn, "${data.aws_s3_bucket.data.arn}/*"]
      Condition = { Bool = { "aws:SecureTransport" = "false" } }
    }]
  })
}

# ---------------- ECR ----------------

resource "aws_ecr_repository" "app" {
  name                 = "${var.prefix}/club-events"
  image_tag_mutability = "IMMUTABLE"
  force_delete         = true

  image_scanning_configuration {
    scan_on_push = true
  }

  encryption_configuration {
    encryption_type = "AES256"
  }
}

resource "aws_ecr_lifecycle_policy" "app" {
  repository = aws_ecr_repository.app.name
  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "Keep the last 15 images"
      selection = {
        tagStatus   = "any"
        countType   = "imageCountMoreThan"
        countNumber = 15
      }
      action = { type = "expire" }
    }]
  })
}

output "bucket_name" {
  value = data.aws_s3_bucket.data.bucket
}

output "bucket_arn" {
  value = data.aws_s3_bucket.data.arn
}

output "ecr_repository_url" {
  value = aws_ecr_repository.app.repository_url
}

output "account_id" {
  value = data.aws_caller_identity.current.account_id
}
