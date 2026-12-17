# Club events — a production-style platform on AWS

A small FastAPI app for club events (title, description, an attachment such as
a poster or agenda), run on a platform I designed and built on AWS for the
CSS4005 Cloud Infrastructure course. The app comes from the
[course template](https://github.com/weeebdev-edu/css4005-final-project); the
platform around it is the project: network, compute, a Kubernetes cluster, a
self-hosted database with a replica, storage, identity, secrets, monitoring,
CI/CD, and drills that prove it survives failures.

Everything is code: one `terraform apply` builds the whole platform in
**about 3 minutes**, and a full rebuild from nothing to serving restored data
took **6 min 53 s**.

**Full write-up with evidence:** [REPORT.md](REPORT.md) ·
**Decisions:** [docs/adr/](docs/adr/README.md) ·
**Evidence:** [docs/evidence/](docs/evidence/README.md) ·
**Cost:** [docs/cost-estimate.md](docs/cost-estimate.md)

## Architecture

![Architecture diagram](docs/architecture.png)

| Layer | What runs there |
|---|---|
| Network | VPC `10.202.0.0/16` in us-east-1a and 1b; public, app and DB subnets in each zone; one NAT instance; S3 gateway endpoint; security groups chained ALB → nodes → DB plus NACLs on the DB tier |
| Entry | Application Load Balancer in both zones, HTTPS (TLS 1.3 policy), HTTP → 301, health check on `/readyz` |
| App | k3s cluster: 1 server + 2 agents across two zones; Traefik ingress on NodePort 30080; Deployment with probes, zone spread, PDB; HPA 2–6 pods at 70 % CPU |
| Database | Self-hosted PostgreSQL 17 primary + streaming replica in the other zone; `credcheck` password policy; TLS only; roles `admin`, `app_rw`, `app_ro`; private DNS `db-primary` / `db-replica` |
| Storage | S3 bucket with versioning, lifecycle, Block Public Access, SSE-KMS; attachments served by 5-minute presigned URLs; `pg_dump` every 15 min; daily EBS snapshots; ECR with immutable tags |
| Secrets & access | Random passwords in SSM Parameter Store (SecureString), fetched at boot by the instance role; no SSH and no public IPs on servers — Session Manager only |
| Observability | CloudWatch agent on every VM; dashboard; 12 alarms to SNS; pod, Traefik and PostgreSQL logs; a saved Logs Insights query that traces one `request_id` |
| CI/CD | GitHub Actions: lint and tests, gitleaks, Terraform fmt/validate + Trivy IaC, image build + Trivy scan, push to ECR, deploy through SSM with a readiness gate and automatic rollback, manual rollback job |

## Proven by drills

| Drill | Result |
|---|---|
| A whole zone down for 7 minutes | 399 of 408 requests succeeded; pods rescheduled to the other zone |
| Pod killed / node VM replaced | New pod in 20 s; new node Ready in 149 s |
| Database primary stopped | Replica promoted, app back on writes in 139 s, 0 acknowledged writes lost |
| Restore the latest backup | 2.4 s into a fresh database |
| Load test (~100 req/s) | HPA scaled 2 → 6 pods and back; p95 0.25 s |
| Pull request that weakened the password policy | Blocked by CI; nothing built or deployed |

## Deploy it

You need an AWS account (I used AWS Academy Learner Lab, `us-east-1`),
Terraform ≥ 1.9, the AWS CLI and Docker.

```bash
# 1. Once per account: create the data bucket (Learner Lab blocks creating it in Terraform)
scripts/bootstrap.sh

# 2. Build the platform; variant values live in infra/terraform.tfvars (no secrets)
cd infra && terraform init && terraform apply && cd ..

# 3. Build and push the image, upload the manifests and deploy through SSM
#    (CI does exactly this on every merge to main)
IMAGE=$(terraform -chdir=infra output -raw ecr_repository_url):$(git rev-parse HEAD)
aws ecr get-login-password | docker login --username AWS --password-stdin "${IMAGE%%/*}"
docker build -t "$IMAGE" . && docker push "$IMAGE"
BUCKET=$(terraform -chdir=infra output -raw bucket_name)
aws s3 cp --recursive k8s/ "s3://$BUCKET/deploy/$(git rev-parse HEAD)/"
aws s3 cp scripts/club-deploy.sh "s3://$BUCKET/deploy/$(git rev-parse HEAD)/club-deploy.sh"
scripts/ssm-run.sh --deploy "$IMAGE" "$(git rev-parse HEAD)"

# 4. Open the app
terraform -chdir=infra output app_url
```

For CI deploys, set the repository secrets `AWS_ACCESS_KEY_ID`,
`AWS_SECRET_ACCESS_KEY`, `AWS_SESSION_TOKEN` and the variable
`DEPLOY_ENABLED=true`. Roll back with **Actions → CI → Run workflow →
rollback**.

Operations: [`scripts/db-failover.sh`](scripts/db-failover.sh) promotes the
replica; [`scripts/teardown.sh`](scripts/teardown.sh) destroys everything,
including the bucket.

## Repository layout

```
app/        FastAPI application (course template, extended)
infra/      Terraform: root module + modules network, security, storage,
            secrets, database, cluster, loadbalancer, monitoring
k8s/        Deployment, Service, Ingress, PDB, HPA
scripts/    bootstrap, deploy over SSM, DB failover, teardown
.github/    CI/CD workflow
docs/       architecture diagram, ADRs, IAM policies, cost estimate, evidence
tests/      unit tests, including the password policy
```

## What I learned

- **"Configured" is not "working".** Every drill found a real bug: a replica
  that never cloned, a password policy that accepted 13 characters, a rebuilt
  database VM that could not adopt its old data. I would run drills from day one.
- **Self-hosting a database moves a lot of work onto you.** Backups, restore
  tests, failover and patching are scripts I wrote and tested. For a real
  product I would choose RDS Multi-AZ.
- **Cost is a design input.** 24/7 this platform costs about USD 116 a month;
  a NAT instance, a gateway endpoint and short retention cut it, and running
  only while working (fast rebuild from code) keeps it within USD 40.
- **Work with the platform's limits.** Learner Lab blocks IAM roles, DLM and
  some S3 calls; I kept the design, changed the mechanism and documented the
  real-account version, including least-privilege policies in
  [docs/iam/](docs/iam/).

## Run locally

Install Docker with Compose and Python 3, then from the repository root:

```powershell
python scripts/init_local.py
docker compose up -d --build --wait
```

Open http://127.0.0.1:8000/ or the interactive API at
http://127.0.0.1:8000/docs. `scripts/init_local.py` generates separate local
credentials in the git-ignored `.env`. Stop with `docker compose down`.

Tests: install `requirements-dev.txt` in a virtual environment, then run
`python -m pytest -q` and `ruff check .`.
