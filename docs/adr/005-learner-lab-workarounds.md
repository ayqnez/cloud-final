# ADR-005: Working around Learner Lab restrictions

**Status:** accepted, December 2026

## Context
The platform runs in AWS Academy Learner Lab. Its service control policy and
the `voclabs` role block several things the design would normally use. Every
item below was hit on the first `terraform apply`.

| Need | Blocked by Learner Lab | What we do instead | What a regular account would use |
|---|---|---|---|
| S3 bucket as a Terraform resource | SCP denies `s3:GetBucketObjectLockConfiguration`, which `aws_s3_bucket` always reads | `scripts/bootstrap.sh` creates the empty bucket; Terraform reads it with a data source and manages versioning, SSE-KMS, lifecycle, public access block, ownership and the TLS-only policy | `aws_s3_bucket` resource |
| EBS snapshot schedule | `dlm:CreateLifecyclePolicy` denied | `pg-snapshot.sh` on each DB node: CHECKPOINT, `ec2 create-snapshot`, delete snapshots older than 7 days, daily from cron | `aws_dlm_lifecycle_policy` (kept in the module behind `use_dlm`) |
| IAM roles per component | Cannot create roles or instance profiles | Every VM uses `LabInstanceProfile` (`LabRole`) | One role per tier with the least-privilege policies in the report |
| Pod identity for S3 | No OIDC provider / IRSA | IMDSv2 required, hop limit 2 on k3s nodes so pods use the node role | IRSA or EKS Pod Identity with a bucket-scoped role |
| Secrets Manager | Not available | SSM Parameter Store `SecureString`, read at boot into 0400 files and at deploy into a Kubernetes Secret | Secrets Manager with rotation |
| CI authentication | No OIDC provider for GitHub | Lab session credentials as repository secrets, refreshed each session | GitHub OIDC with a deploy role |
| Budget alert | AWS Budgets denied | Lab spend counter; `aws_budgets_budget` behind `create_budget` | Budget at USD 40 with SNS alerts |

## Consequences
- The design stays the same; only the mechanism changes, and each workaround
  is one switch away from the regular-account version.
- `LabRole` is far broader than least privilege. The report lists the policy
  each component would get in a regular account.
- Hop limit 2 lets any pod use the node's role; accepted risk, documented in
  the security findings.
