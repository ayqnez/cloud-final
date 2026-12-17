# CSS4005 Final Project Report

> Platform for **Club events** on AWS Learner Lab, built with Terraform and
> run on a self-managed k3s cluster with a self-hosted PostgreSQL primary and
> replica. Every claim links to evidence in [`docs/evidence/`](docs/evidence/README.md)
> (raw command output, UTC times) or to the file that implements it.
> The live demo was recorded on 17 December 2026 on a fresh build; the
> platform was torn down afterwards.

## 0. Cover

| | |
|---|---|
| Student | Ayan Kassen, student ID: s23067359 |
| Course / stream | CSS4005 · stream: CSS4005-ENG-2 |
| Track | AWS Learner Lab |
| Region / zones | `us-east-1`, zones `us-east-1a`, `us-east-1b` |
| Repository | https://github.com/ayqnez/cloud-final (public) |
| Demo video (if torn down) | [Demo video, about 8 min (Google Drive)](https://drive.google.com/drive/folders/16oR3PjH_NzSzHnO8U9mgXnWc3A1N7Tpc?usp=sharing) |
| Submission date | 18 December 2026 (final exam day) |

## 1. Variant applied

All values live in one file, [`infra/terraform.tfvars`](infra/terraform.tfvars);
modules read them from there.

| Field | My value | Where it is applied (file / evidence) |
|---|---|---|
| `theme` | Club events | `APP_NAME` in [`infra/terraform.tfvars`](infra/terraform.tfvars) → `/info` returns `"app":"Club events"` ([ci-deploy.txt](docs/evidence/ci-deploy.txt)); item type is a club event ("Board Game Night") |
| `resource_prefix` | `ci-ayan-kassen-6280` | Every resource name and the `Project` default tag ([`infra/versions.tf`](infra/versions.tf)); SSM path `/ci-ayan-kassen-6280/…`; teardown inventory filters on it ([teardown.txt](docs/evidence/teardown.txt)) |
| `vpc_cidr` | `10.202.0.0/16` | [`infra/modules/network/main.tf`](infra/modules/network/main.tf), six /24 subnets (§3) |
| `traffic_pattern` | steady | Fixed 3 nodes, HPA 2–6 with a 120 s scale-down window ([`k8s/hpa.yaml`](k8s/hpa.yaml)); 6-minute steady load test ([hpa-load-test.txt](docs/evidence/hpa-load-test.txt)) |
| `rpo` | 15 min | `pg_dump` every 15 min + async streaming replica ([`postgres.sh.tftpl`](infra/modules/database/postgres.sh.tftpl)); failover lost 0 acknowledged writes ([db-failover.txt](docs/evidence/db-failover.txt)) |
| `rto` | 1 h | Restore 2.4 s ([db-restore.txt](docs/evidence/db-restore.txt)); failover 139 s ([db-failover.txt](docs/evidence/db-failover.txt)); full rebuild 6 min 53 s ([rebuild-from-scratch.txt](docs/evidence/rebuild-from-scratch.txt)) |
| `monthly_budget_usd` | 40 | `aws_budgets_budget` at USD 40 ([`monitoring/main.tf`](infra/modules/monitoring/main.tf), blocked in Learner Lab); lab spend counter ([screenshot](docs/evidence/screenshots/08-learner-lab-spend.png)); [cost estimate](docs/cost-estimate.md) |
| `db_engine` | postgresql | PostgreSQL 17 primary + replica on two VMs in two zones ([`infra/modules/database/`](infra/modules/database/)) |
| `clickhouse_required` | no | Not deployed; `/info` returns `"analytics":false` |
| `cluster` | k3s-fixed-3-nodes | 1 server + 2 agents created by Terraform ([`infra/modules/cluster/`](infra/modules/cluster/)) |
| `hpa_cpu_target` | 70 % | [`k8s/hpa.yaml`](k8s/hpa.yaml) `averageUtilization: 70` |
| `password_min_length` | 14 | DB: `credcheck.password_min_length = 14` ([db-password-policy.txt](docs/evidence/db-password-policy.txt)); app default `PASSWORD_MIN_LENGTH=14` ([`app/config.py`](app/config.py)); CI test ([`tests/test_app.py`](tests/test_app.py)) that blocked a change to 8 ([ci-blocked-run.txt](docs/evidence/ci-blocked-run.txt)) |
| `password_require_symbol` | no | `credcheck.password_min_special = 0`; app `PASSWORD_REQUIRE_SYMBOL=false`; 14 characters without a symbol accepted in DB and app |
| `alert_cpu_pct` | 80 % | One CloudWatch alarm per VM, CPU > 80 % for 2 × 5 min ([`monitoring/main.tf`](infra/modules/monitoring/main.tf)) |
| `alert_5xx_per_min` | 20 | Metric-math alarm on ALB + target 5xx > 20 per 60 s; fired and resolved during the failover drill |
| `backup_retention_days` | 7 | S3 lifecycle `backups/` 7 days; snapshot pruning 7 days; log retention 7 days |

## 2. Architecture

### 2.1 Diagram

![Architecture](docs/architecture.png)

Source: [`docs/architecture.mmd`](docs/architecture.mmd). A request enters the
ALB on 443 (80 redirects), goes to Traefik on NodePort 30080 on any of the
three nodes, reaches a pod, and the pod talks TLS to `db-primary` in the
private Route 53 zone. The primary streams WAL to the replica in the other
zone and writes a `pg_dump` to S3 every 15 minutes through the S3 gateway
endpoint. Private VMs reach the internet only through the NAT instance; there
is no SSH: all access goes through SSM.

### 2.2 Shared responsibility

| Layer | AWS | Me (this design) |
|---|---|---|
| Hardware, hypervisor, physical network, AZ power | ✔ | |
| VPC, subnets, routes, SGs, NACLs | provides the service | design and rules (§3) |
| Guest OS (Ubuntu 24.04, AL2023 on NAT), patches, sshd | | ✔ apt/dnf updates at boot, sshd hardened |
| NAT | NAT Gateway would be AWS's | ✔ NAT instance is mine: patching, forwarding, failure |
| Kubernetes (k3s) control plane, upgrades, etcd/sqlite backup | EKS would own the control plane | ✔ all of it |
| Load balancer availability | ✔ ALB in two zones | listener, TLS policy, health checks |
| **Database**: install, replication, failover, backups, restore tests, tuning, minor/major upgrades, password policy | RDS would do most of this | ✔ **all moved to me** because the DB is self-hosted |
| Object storage durability | ✔ | encryption, BPA, lifecycle, URLs |
| Secrets at rest | ✔ KMS | which secrets, who reads them, rotation |
| Application, image, CI/CD, data | | ✔ |

Self-hosting PostgreSQL turns five managed features (automated backups,
point-in-time restore, Multi-AZ failover, patching, monitoring) into scripts
and drills I wrote and ran: [`pg-backup`, `pg-snapshot`, `pg-metrics`](infra/modules/database/postgres.sh.tftpl),
[`scripts/db-failover.sh`](scripts/db-failover.sh), and the drills in §7.

### 2.3 Architecture Decision Records (≥ 4)

Full records in [`docs/adr/`](docs/adr/README.md), each with context,
options, decision and consequences:

| ADR | Decision | Main trade-off |
|---|---|---|
| [001](docs/adr/001-nat-instance.md) | One t3.micro NAT instance instead of NAT Gateways | USD 7.6 vs 33–66 a month; a zone-A outage cuts egress (not user traffic) |
| [002](docs/adr/002-postgresql-streaming-replication.md) | PostgreSQL 17, async streaming replica, scripted failover | RPO ≈ seconds with no write latency cost; failover is operator-run, not automatic |
| [003](docs/adr/003-k3s-topology-and-ingress.md) | k3s 1 server + 2 agents, Traefik NodePort behind a Terraform ALB | Fits the variant and Learner Lab (no IRSA); losing zone A loses the control plane |
| [004](docs/adr/004-tls-self-signed-acm.md) | Self-signed certificate imported into ACM, TLS 1.3 policy | No domain needed; browsers warn |
| [005](docs/adr/005-learner-lab-workarounds.md) | Learner Lab workarounds and their regular-account versions | Same design, different mechanism (bucket bootstrap, cron snapshots, LabRole, SSM secrets) |

## 3. Networking

**Subnet plan** — `cidrsubnet(10.202.0.0/16, 8, n)` in
[`network/main.tf`](infra/modules/network/main.tf):

| Tier | Zone | CIDR | Route table |
|---|---|---|---|
| public-a | us-east-1a | 10.202.0.0/24 | `0.0.0.0/0` → internet gateway |
| public-b | us-east-1b | 10.202.1.0/24 | `0.0.0.0/0` → internet gateway |
| app-a | us-east-1a | 10.202.10.0/24 | `0.0.0.0/0` → NAT instance ENI; S3 prefix list → gateway endpoint |
| app-b | us-east-1b | 10.202.11.0/24 | same (single NAT, ADR-001) |
| db-a | us-east-1a | 10.202.20.0/24 | same |
| db-b | us-east-1b | 10.202.21.0/24 | same |

**Security groups** ([`security/main.tf`](infra/modules/security/main.tf)) are
chained by reference, not by CIDR:

| Rule | Source | Port | Why |
|---|---|---|---|
| alb ← internet | 0.0.0.0/0 | 80, 443 | Public entry; 80 only answers 301 to HTTPS |
| alb → node | SG `node` | 30080 | ALB may reach only the Traefik NodePort |
| node ← alb | SG `alb` | 30080 | Nodes accept web traffic only from the ALB |
| node ← node | SG `node` | all | k3s API 6443, kubelet 10250, flannel 8472/udp |
| db ← node | SG `node` | 5432 | Only the app tier reaches PostgreSQL |
| db ← db | SG `db` | 5432 | Streaming replication between the two DB VMs |
| nat ← VPC | 10.202.0.0/16 | all | Traffic to translate; nothing from the internet |
| default SG | — | none | Emptied by Terraform so nothing can use it |

**Second layer: NACLs.** The DB NACL allows 5432 only from the app and DB
subnets, then **denies 5432 from 0.0.0.0/0 at rule 190** before the
ephemeral-port rule (300) that would otherwise include it. The app NACL admits
only VPC traffic plus return traffic on 1024–65535. So even a wrong SG rule
cannot expose the database or let the public tier reach it.

**Evidence** — [network-reachability.txt](docs/evidence/network-reachability.txt):
from the NAT instance in the public tier, `10.202.20.65:5432`,
`10.202.21.60:5432` and the NodePort are **BLOCKED**; from the internet the
DB has no route (private address, no public IP); only the NAT has a public IP;
the only `0.0.0.0/0` ingress rules in the project are ALB 80/443.

## 4. Compute, Linux and the Kubernetes cluster

**Templates and startup scripts.** Each VM is an `aws_instance` with
gzip-compressed user data rendered from a template:
[`templates/common.sh.tftpl`](infra/templates/common.sh.tftpl) (wait for
network, apt with retries, AWS CLI, CloudWatch agent, sshd hardening, secret
fetch), then [`k3s.sh.tftpl`](infra/modules/cluster/k3s.sh.tftpl) for nodes or
[`postgres.sh.tftpl`](infra/modules/database/postgres.sh.tftpl) for DB VMs.
User data contains **no secrets**: only SSM parameter names; values are read
at boot with the instance role and written to `/etc/club/secrets/*` with mode
0400 (subshell `umask 077`).

**Hardening.** No key pair and no port 22 in any SG; access is SSM Session
Manager / Run Command only. IMDSv2 required (hop limit 2 on k3s nodes for
pods, 1 on the DB VMs). Root volumes and the DB data volume are encrypted gp3.
PostgreSQL runs as `postgres`, the app container as uid 10001 with a
read-only root filesystem, no privilege escalation and all capabilities dropped.
`unattended-upgrades` applies security patches; `PasswordAuthentication no` and
`PermitRootLogin no` in sshd.

`systemctl status` and `ss -tulpn` on a node and on the DB primary
([linux-hardening.txt](docs/evidence/linux-hardening.txt)) showed one gap:
Ubuntu 24.04 socket-activates sshd, so port 22 was listening although no SG
allows it. The startup template now runs `systemctl disable --now ssh.socket
ssh.service`; after the fix the only listeners are k3s (6443 and 10250,
node SG only), PostgreSQL 5432 (app and DB SGs only) and loopback services,
verified again on a node rebuilt from the template.

**Cluster** ([`cluster/main.tf`](infra/modules/cluster/main.tf)):
`node-1` (k3s server, us-east-1a) and `node-2`, `node-3` (agents, us-east-1b),
k3s v1.32.13, t3.small. Nodes per zone, from
[self-healing.txt](docs/evidence/self-healing.txt):

```
ci-ayan-kassen-6280-node-1   Ready   control-plane,master   us-east-1a
ci-ayan-kassen-6280-node-2   Ready   <none>                 us-east-1b
ci-ayan-kassen-6280-node-3   Ready   <none>                 us-east-1b
```

**Workload** ([`k8s/deployment.yaml`](k8s/deployment.yaml),
[`k8s/service-ingress.yaml`](k8s/service-ingress.yaml)): 2 replicas,
`maxUnavailable: 0`, `maxSurge: 1`; requests 100m / 160Mi, limits 500m /
320Mi; readiness `/readyz`, liveness `/healthz`; `runAsNonRoot`, uid 10001,
read-only root FS, no privilege escalation; topology spread across
`topology.kubernetes.io/zone` and hostname; `preStop` sleep 5 s; PDB
`minAvailable: 1`. Service (ClusterIP) → Traefik Ingress → NodePort 30080 →
ALB. Configuration is a ConfigMap built at deploy time; the Secret
`club-secrets` is created from SSM by
[`scripts/club-deploy.sh`](scripts/club-deploy.sh) and mounted as files
(`/run/secrets/club`, mode 0440) read through `*_FILE` variables. A hash of the
config in the pod template rolls the pods when configuration changes.

**HPA** ([`k8s/hpa.yaml`](k8s/hpa.yaml)): min 2, max 6, CPU 70 %, scale-down
stabilization 120 s. Under load it went 2 → 6 and back to 2
([hpa-load-test.txt](docs/evidence/hpa-load-test.txt)).

**Rolling update and rollback.** The CI deploy of 6cb6297 replaced both pods
with zero 5xx at the ALB; `kubectl rollout history` shows revision 3
(fa47fa7) → 4 (6cb6297) ([ci-deploy.txt](docs/evidence/ci-deploy.txt)).
Rollback is `club-deploy.sh --rollback` (`kubectl rollout undo` + status
wait), run by the `rollback` CI job (`workflow_dispatch`). Demonstrated on
17 December ([rollback.txt](docs/evidence/rollback.txt), and in the video): a
bad release with a non-existent image stayed in `ImagePullBackOff` while both
old pods kept serving (`maxUnavailable: 0`); CI run #23 rolled it back through
SSM in 23 s, and `rollout history` shows revision 6 `bad release` → 7, the
previous image.

**Zone failure drill** ([zone-failure.txt](docs/evidence/zone-failure.txt)):
both us-east-1b nodes stopped for 7 minutes while a client called the API
every 0.5 s. 399 of 408 requests succeeded; the 9 failures fell within the
first 45 s (two failed ALB health checks plus the node NotReady delay). After
300 s Kubernetes evicted the pod from node-2 and recreated it on node-1; when
the zone came back all three nodes returned Ready.

## 5. Load balancing and auto scaling

**ALB** ([`loadbalancer/main.tf`](infra/modules/loadbalancer/main.tf)):
internet-facing in public-a and public-b; listener 443 with
`ELBSecurityPolicy-TLS13-1-2-2021-06`; listener 80 → 301 to HTTPS; target
group on port 30080 with all three nodes, health check `GET /readyz`, matcher
200, every 10 s. `/readyz` checks the DB and storage, so a pod that loses the
DB leaves the pool.

**Scaling fit to `steady`.** Pods scale with the HPA (2–6 at 70 % CPU) for
day-to-day variation; nodes are fixed at three by the variant, with capacity
for 6 pods at their requests on three t3.small. A steady pattern does not need
node autoscaling or aggressive scale-down, hence the 120 s stabilization.

**Load test** ([hpa-load-test.txt](docs/evidence/hpa-load-test.txt)): `hey`,
30 concurrent clients for 6 minutes against `/api/items` through the ALB:
34 816 × 200, 97 req/s, p95 0.25 s; HPA 2 → 6 within about 20 s, then back to
2 after the load. Graphs after the rebuild (90 s at 49 req/s, p95 0.22 s):
[requests/5xx](docs/evidence/screenshots/01-alb-requests-5xx.png),
[latency](docs/evidence/screenshots/02-latency-p50-p95-p99.png),
[targets](docs/evidence/screenshots/03-target-health.png),
[CPU](docs/evidence/screenshots/04-cpu-per-vm.png).

**Self-healing** ([self-healing.txt](docs/evidence/self-healing.txt)): a
deleted pod was replaced in 20 s with no failed requests; node-3 was drained
and replaced with `terraform apply -replace` and was Ready again 149 s later.
Three client timeouts happened while the ALB still targeted the removed node:
lesson learned, deregister the target before deleting the node.

**HTTPS**: Terraform generates a key and self-signed certificate (`tls`
provider) and imports it into ACM (ADR-004). Verified: HTTP returns 301 to
HTTPS.

## 6. Storage

Bucket `ci-ayan-kassen-6280-data-<account>` ([`storage/main.tf`](infra/modules/storage/main.tf)):

- **Versioning** enabled; **Block Public Access** all four on; object
  ownership `BucketOwnerEnforced`; **SSE-KMS** default encryption; bucket
  policy denies any request without TLS.
- **Lifecycle**: `backups/` expire after 7 days (variant); old versions of
  `items/` after 30 days; `deploy/` bundles after 30 days; incomplete
  multipart uploads of `items/` aborted; noncurrent versions of `backups/`
  and `deploy/` removed after 1 day.
- **Presigned URLs**: attachments are never public. `GET /api/items/1/attachment`
  answers 307 to a SigV4 URL with `X-Amz-Expires=300`; following it returns
  the file (200), and the bucket itself returns 403
  ([rebuild-from-scratch.txt](docs/evidence/rebuild-from-scratch.txt)). The
  same URL fetched after 300 s returns 403 `Request has expired`
  ([presigned-expiry.txt](docs/evidence/presigned-expiry.txt)). SigV4
  is required because the objects are KMS-encrypted ([`app/storage.py`](app/storage.py)).
- **ECR**: `IMMUTABLE` tags, scan on push, lifecycle keeps 15 images.
- **DB data disk**: separate encrypted 10 GB gp3 volume per DB VM, mounted by
  label `pgdata`; daily `pg-snapshot.sh` (CHECKPOINT, `create-snapshot`, delete
  snapshots older than 7 days) — cron instead of DLM, which Learner Lab denies
  (ADR-005).

## 7. Self-hosted database

**Engine and placement.** PostgreSQL 17 (PGDG) on Ubuntu 24.04, `pg-1` in
db-a (us-east-1a) and `pg-2` in db-b (us-east-1b). Asynchronous streaming
replication over TLS as role `replicator`; the replica is cloned once with
`pg_basebackup`. Clients use `db-primary.ci-ayan-kassen-6280.internal`
(Route 53, TTL 30 s). Lag is published every minute and stayed under 0.25 s
([graph](docs/evidence/screenshots/06-pg-replication.png)).

**Roles** ([`roles.sql`](infra/modules/database/roles.sql),
[db-roles.txt](docs/evidence/db-roles.txt), run from a pod):

| Role | Grants | Denied action shown |
|---|---|---|
| `admin` | owns `club_events`, schema DDL | — |
| `app_rw` | SELECT/INSERT/UPDATE/DELETE on app tables | `CREATE ROLE`, `CREATE DATABASE`, `DROP DATABASE`, `ALTER SYSTEM` → permission denied |
| `app_ro` | SELECT only | `INSERT`, `DELETE` → `permission denied for table items` |

App connections use TLS 1.3; `pg_hba.conf` has only `hostssl` lines for the
app and DB subnets.

**Password policy** ([db-password-policy.txt](docs/evidence/db-password-policy.txt)):
the `credcheck` extension enforces min length 14, ≥ 1 digit, upper and lower
case, no user name, symbols optional. Rejected: 13 characters, no digit,
letters only, containing the user name. Accepted: 14 characters without a
symbol. The app endpoint `POST /api/admin/check-password` applies the same
rules and is covered by CI tests; a PR weakening it to 8 was blocked
([ci-blocked-run.txt](docs/evidence/ci-blocked-run.txt)). The stock
`passwordcheck` module was tried first and accepted a 13-character password
(it has no length setting in PostgreSQL 17); the drill caught it.

**Backups vs RPO 15 min.** Replication gives an RPO of seconds while the
replica is healthy; the `pg_dump -Fc` to S3 every 15 minutes bounds the loss
at 15 minutes if both nodes are lost; daily EBS snapshots add a disk-level
copy. All kept 7 days.

**Restore test** ([db-restore.txt](docs/evidence/db-restore.txt)): newest
dump downloaded from S3 and restored into a new database in **2.4 s**; row
counts and content match production. After the full rebuild the production DB
was restored the same way in 0.1 s with all 49 rows
([rebuild-from-scratch.txt](docs/evidence/rebuild-from-scratch.txt)).

**Failover drill** ([db-failover.txt](docs/evidence/db-failover.txt)): one
write per second through the ALB; the primary was hard-stopped; after 60 s of
simulated detection `scripts/db-failover.sh` fenced the old primary, promoted
the replica (`pg_promote`), repointed `db-primary` and restarted the pods.

| | Result | Target |
|---|---|---|
| Write outage | 139 s (60 s detection + 14 s promote/DNS + 66 s pod restart) | RTO 3600 s |
| Data loss | 0 of 48 acknowledged writes | RPO 15 min |
| Rebuild old primary as replica | `db_primary_node = "replica"` + `terraform apply -replace`; streaming again | — |

The drill also exposed a bug (a rebuilt VM could not adopt its old data
directory), fixed in `postgres.sh.tftpl` and re-verified.

**Self-hosted vs managed (RDS PostgreSQL Multi-AZ):**

| | Self-hosted (this build) | RDS Multi-AZ |
|---|---|---|
| Backups | Scripts: 15-min `pg_dump` + daily snapshots; restore tested by hand | Automated daily snapshot + PITR to 5 min, one click |
| Patching | apt on my VMs; major upgrade = new cluster + dump/restore | Maintenance window, managed minor/major upgrades |
| Failover | Script run by an operator, 139 s incl. detection | Automatic, typically 60–120 s, DNS handled |
| Monitoring | My metrics script + CloudWatch alarms | Enhanced Monitoring, Performance Insights |
| Cost (2 × t3.micro class) | ≈ USD 15/month VMs + 40 GB gp3 | db.t3.micro Multi-AZ ≈ USD 25–30/month + storage |
| Effort | High: every item above is my code and my drill | Low |
| Control | Full: extensions (`credcheck`), config, `pg_hba` | Limited to supported extensions and parameters |

**Conclusion:** for a course platform with a USD 40 budget self-hosting is
cheaper and taught me what a managed service hides, but the operational risk
(manual failover, my backup scripts) is real. For production I would choose
RDS Multi-AZ and spend the saved effort on the application.

## 8. Identity and secrets

**Roles.** Learner Lab cannot create IAM roles, so every VM uses
`LabInstanceProfile` and CI uses lab session keys (ADR-005). The policies I
would attach in a regular account, scoped to this project's ARNs:

| Principal | Policy | Can do |
|---|---|---|
| k3s nodes | [`k3s-node-role.json`](docs/iam/k3s-node-role.json) | SSM agent; read 3 named parameters; pull one ECR repo; R/W `items/*`, read `deploy/*`; logs to 3 groups; metrics in its namespace |
| DB VMs | [`db-node-role.json`](docs/iam/db-node-role.json) | SSM agent; read `/…/db/*`; R/W `backups/*`; snapshot and delete only `Project`-tagged volumes/snapshots; logs; metrics |
| CI deploy | [`ci-deploy-role.json`](docs/iam/ci-deploy-role.json) + [OIDC trust](docs/iam/ci-deploy-trust.json) | Push one ECR repo; write `deploy/*`; `SendCommand` only `AWS-RunShellScript` only on the instance tagged `Role=k3s-server`; assumable only from `main` of this repo |
| Pods | (IRSA / Pod Identity) | Would get the S3 part of the node role; today they use the node role via IMDS hop limit 2 (accepted risk, §10) |

**Secrets** ([`secrets/main.tf`](infra/modules/secrets/main.tf)): Terraform
generates 32-character random passwords for `postgres`, `admin`, `app_rw`,
`app_ro`, `replicator`, the app `secret_key` and the k3s token, stored only as
SSM **SecureString** under `/ci-ayan-kassen-6280/{db,app,k3s}/…`. DB and k3s
VMs fetch them at boot into `/etc/club/secrets` (root or `postgres`, mode
0400). At deploy, `club-deploy.sh` creates the Kubernetes Secret from SSM; pods
read files mounted with mode 0440, never environment values.

**Nothing secret in git, images, user data or outputs:** gitleaks scans the
whole history in CI (green, [ci-deploy.txt](docs/evidence/ci-deploy.txt));
the image contains only the venv and the app ([`Dockerfile`](Dockerfile));
user data contains parameter names only; no Terraform output is a secret;
`terraform.tfstate` and plan files are git-ignored ([`.gitignore`](.gitignore)).
Bootstrap logs shipped to CloudWatch were checked for secret values (0 hits)
after `set -x` was removed.

**Rotation plan.** Per secret: write a new value to SSM (new version), then
(1) DB roles: `ALTER ROLE … PASSWORD` on the primary, re-run the deploy so the
Secret and pods pick it up, keep the old password valid until the rollout
finishes; (2) `secret_key`: redeploy; the app signs nothing with it today (it is only
validated at start and redacted from logs), so a rolling update is enough; (3) k3s token: rotate with `k3s token rotate`, then replace agents
one by one with `terraform apply -replace`. Target: every 90 days and after
any suspected leak. Lab session keys rotate by themselves every session.

## 9. Containers and CI/CD

**Image** ([`Dockerfile`](Dockerfile)): two-stage build on
`python:3.12-slim` (dependencies in a venv, then only the venv and `app/`),
runs as uid 10001, `HEALTHCHECK` on `/healthz`, graceful shutdown. Pushed to
ECR as `…/ci-ayan-kassen-6280/club-events:<git-sha>`; the repository has
**immutable tags** and scan on push. Trivy fails the build on CRITICAL.

**Pipeline** ([`.github/workflows/ci.yml`](.github/workflows/ci.yml)):

| Job | Runs on | What |
|---|---|---|
| `test` | push, PR | ruff lint + format check, pytest (incl. password policy) |
| `secrets-scan` | push, PR | gitleaks over the full history |
| `terraform` | push, PR | `fmt -check`, `validate`, Trivy IaC (HIGH/CRITICAL) |
| `image` | after `test` | build, Trivy image scan, push to ECR on `main` |
| `deploy` | `main` only | upload manifests + deploy script to S3, `club-deploy.sh` through SSM; fails and rolls back if the rollout never becomes ready |
| `rollback` | manual | `club-deploy.sh --rollback` through SSM |

- Green run with deploy: run #11, 2 m 25 s, version 6cb6297 live, no 5xx
  during the rollout ([ci-deploy.txt](docs/evidence/ci-deploy.txt)).
- Run blocked by a check: run #12, PR lowering the password minimum to 8, red
  at `test`, `image` and `deploy` skipped
  ([ci-blocked-run.txt](docs/evidence/ci-blocked-run.txt),
  [screenshot](docs/evidence/screenshots/09-ci-blocked-pr.png)).
- Rollback from CI: run #23 (`workflow_dispatch`, input `rollback`), green,
  `kubectl rollout undo` through SSM in 23 s
  ([rollback.txt](docs/evidence/rollback.txt)). A first attempt failed before
  reaching AWS because the repository secrets still held expired lab keys:
  the lab-credential limitation described below.

**CI authentication.** Learner Lab cannot create an OIDC provider or role, so
the lab's temporary session credentials are stored as repository secrets and
refreshed each session; the deploy job is also gated by the repository
variable `DEPLOY_ENABLED`. In a regular account CI would assume
[`ci-deploy-role`](docs/iam/ci-deploy-role.json) through GitHub OIDC with no
stored keys.

## 10. Security checks — findings table

| Check | Tool | Finding | Severity | Status |
|---|---|---|---|---|
| Secret scan | gitleaks (CI, full history) | None. Plan file with secrets nearly committed early on | — | Fixed: removed before push, `*.tfplan` ignored |
| Image scan | Trivy (CI) + ECR scan on push | No CRITICAL with a fix | — | Pass; build fails on CRITICAL |
| IaC scan | Trivy config (CI) | SNS alarm topic not encrypted (AVD-AWS-0095) | HIGH | Fixed: `alias/aws/sns` |
| IaC scan | Trivy config | Topic uses AWS-managed, not customer key (AVD-AWS-0136) | HIGH | Accepted: CMK costs USD 1/month each and would be orphaned per lab session |
| IaC scan | Trivy config | Internet-facing ALB (AVD-AWS-0053); ingress 0.0.0.0/0 on ALB 80/443 (AVD-AWS-0107) | HIGH | Accepted: the ALB is the only public entry; 80 only redirects ([`.trivyignore`](infra/.trivyignore)) |
| IaC scan | Trivy config | Egress to 0.0.0.0/0 from nodes and DB VMs (AVD-AWS-0104) | HIGH | Accepted: needed for packages and AWS APIs through the NAT; the NACLs and the absence of public IPs keep inbound closed |
| Password policy | DB credcheck + app + CI test | Stock `passwordcheck` accepted 13 characters | HIGH | Fixed: credcheck; DB, app and CI all enforce 14 |
| Network review | manual + reachability test | DB unreachable from public tier and internet | — | Pass ([evidence](docs/evidence/network-reachability.txt)) |
| Network review | manual | Single NAT instance is a single point of egress failure | LOW | Accepted for budget (ADR-001) |
| Host review | `ss -tulpn` on node and DB VM | sshd socket-activated on port 22 (unused, blocked by SGs) | LOW | Fixed: disabled in the startup template, verified on a rebuilt node ([evidence](docs/evidence/linux-hardening.txt)) |
| Storage review | manual | Bucket private, BPA, TLS-only policy, SSE-KMS, presigned 5-min URLs | — | Pass |
| IAM review | manual | `LabRole` far broader than needed; pods inherit node role via IMDS hop limit 2 | MEDIUM | Accepted (Learner Lab); least-privilege policies documented (§8) |
| Bootstrap logs | manual | `set -x` would have printed secrets into CloudWatch | HIGH | Fixed before any secret was logged; logs checked |
| TLS | manual | Self-signed certificate (browser warning); app→DB TLS 1.3; TLS 1.3 policy at the ALB | LOW | Accepted (no domain, ADR-004) |

## 11. Infrastructure as Code

```
infra/
├── main.tf  variables.tf  outputs.tf  versions.tf  terraform.tfvars
├── templates/common.sh.tftpl
└── modules/
    ├── network/       VPC, 6 subnets, IGW, NAT instance, routes, S3 endpoint, NACLs
    ├── security/      SG chain alb → node → db
    ├── storage/       bucket settings, policy, lifecycle; ECR
    ├── secrets/       random passwords → SSM SecureString
    ├── database/      2 PostgreSQL VMs, data volumes, Route 53 zone/records
    ├── cluster/       k3s server + 2 agents, log groups
    ├── loadbalancer/  ALB, listeners, target group, ACM certificate
    └── monitoring/    SNS, 12 alarms, dashboard, saved query, budget
k8s/       deployment, service + ingress + PDB, HPA
scripts/   bootstrap, club-deploy, ssm-run, db-failover, teardown
```

**State.** Local state on the operator machine, git-ignored, backed up before
every destroy. Learner Lab sessions make a remote S3 backend fragile (the
bucket itself is bootstrapped outside Terraform); in a regular account the
backend would be S3 with versioning, SSE-KMS and native lock files
(`use_lockfile = true`).

**fmt / validate in CI**: the `terraform` job, green on every run since the
workflow was fixed (runs #8–#12).

**Reproducibility** ([rebuild-from-scratch.txt](docs/evidence/rebuild-from-scratch.txt)):
`terraform destroy` 347 s (98 resources) → `terraform apply` from an empty
state **195 s in one pass** → nodes and DB ready → app deployed → DB restored
from S3. Serving restored data **6 min 53 s** after apply started; all 12
alarms OK.

## 12. Monitoring and logging

**Dashboard** `ci-ayan-kassen-6280-club-events`
([`monitoring/main.tf`](infra/modules/monitoring/main.tf)), rendered from the
API ([`screenshots/`](docs/evidence/screenshots/)): ALB requests and 5xx,
latency p50/p95/p99, healthy/unhealthy targets, CPU and memory per VM,
replication lag and streaming replicas, connections per DB node, app errors
from logs, and pod-level widgets: ready pods, HPA replicas and pod restarts,
published every minute from the k3s server by `club-pod-metrics` (installed by
[`club-deploy.sh`](scripts/club-deploy.sh)). Under load the widget shows the
HPA going 2 → 6 → 2
([screenshot](docs/evidence/screenshots/10-pods-hpa-replicas.png),
[restarts](docs/evidence/screenshots/11-pod-restarts.png)).

**Alarms (12)**, all to one SNS topic:

| Alarm | Threshold |
|---|---|
| CPU per VM × 5 | > 80 % (variant), 2 × 5 min |
| 5xx per minute | ALB + target 5xx > 20 in 60 s (variant) |
| Unhealthy targets | > 0 for 2 × 1 min |
| p95 latency | > 1 s for 5 × 1 min |
| Replication lag | > 60 s for 3 × 1 min, missing data = breaching |
| No streaming replica | < 1 for 3 min, missing data = breaching |
| DB disk × 2 | > 80 % (5 min) |

**Firing → resolving** ([db-failover.txt](docs/evidence/db-failover.txt)):
during the failover drill `5xx-per-minute` went OK → ALARM at 16:22:40 and back
to OK at 16:24:40; `unhealthy-targets` 16:22:59 → 16:24:59;
`pg-no-streaming-replica` 16:23:43 → 16:31:43 after the old primary was
rebuilt as a replica.

**Logs.** The CloudWatch agent ships pod logs (`/ci-ayan-kassen-6280/app`),
Traefik (`/ingress`), PostgreSQL (`/postgres`) and bootstrap logs, 7 days
retention. The app logs one JSON line per request with a `request_id` that is
also returned as `X-Request-ID`. The saved query
`ci-ayan-kassen-6280/trace-request-id` found request `58338a8eac3142c4`
with its node, method, path, status 201 and 8.3 ms
([logs-insights-trace.txt](docs/evidence/logs-insights-trace.txt)).

## 13. High availability, Well-Architected and cost

**Drills summary**

| Drill | Result | Evidence |
|---|---|---|
| Zone B down 7 min | 399/408 OK, failures only in the first 45 s, pod rescheduled | [zone-failure.txt](docs/evidence/zone-failure.txt) |
| Pod kill / node replace | 20 s / 149 s | [self-healing.txt](docs/evidence/self-healing.txt) |
| DB failover | 139 s, 0 writes lost | [db-failover.txt](docs/evidence/db-failover.txt) |
| Restore | 2.4 s | [db-restore.txt](docs/evidence/db-restore.txt) |
| Full rebuild | 6 min 53 s | [rebuild-from-scratch.txt](docs/evidence/rebuild-from-scratch.txt) |

**Well-Architected review**

- **Operational excellence.** Everything is code (Terraform, manifests,
  scripts), deployed by CI with a readiness gate and rollback; every
  operational procedure was run as a drill and recorded. Weak spot: DB
  failover is a manual script.
- **Security.** Three tiers with SG chaining and NACLs, no SSH, no public IPs
  except NAT/ALB, secrets only in SSM, TLS everywhere a user or the app
  connects, server-side password policy, scans in CI (§10). Weak spot:
  `LabRole` breadth.
- **Reliability.** Two zones for the ALB, nodes and DB; PDB and zone spread;
  replica plus 15-minute dumps; drills show RTO and RPO met with wide margin.
  Weak spots: single NAT, single k3s server (zone A), manual DB failover.
- **Performance efficiency.** p95 0.25 s at ~100 req/s on t3.small nodes; HPA
  adds pods in about 20 s; burstable instances suit a steady low load.
- **Cost optimization.** NAT instance, S3 gateway endpoint, smallest working
  instances, 7-day retention everywhere, destroy-when-idle (§ below).
- **Sustainability.** Small burstable instances, no idle capacity beyond the
  variant's fixed nodes, the whole stack destroyed between sessions.

**Cost** ([docs/cost-estimate.md](docs/cost-estimate.md)): 24/7 as built
≈ **USD 116/month**, 2.9× the USD 40 budget; the ALB and three public IPv4
addresses alone cost USD 33. Optimized 24/7 (Graviton, Spot agents, smaller
disks) ≈ USD 85. Run 8 h × 22 days and destroyed otherwise ≈ **USD 33**,
within budget, which the 7-minute rebuild makes practical. Actual: Learner Lab
counter USD 12.9 → 13.1 on 15 December (counter lags 8–12 h; ≈ USD 0.6 by
rates for 3.5 h) — [screenshot](docs/evidence/screenshots/08-learner-lab-spend.png).
Budget alert at USD 40: `aws_budgets_budget` (80 % forecast, 100 % actual)
defined in Terraform, denied by Learner Lab, so the lab counter is the
control. Optimizations: (1) NAT instance instead of gateways, (2) S3 gateway
endpoint, (3) 7-day lifecycle/retention and ECR image limit, (4) smallest
working instance sizes, (5) destroy when idle.

**Teardown proof** ([teardown.txt](docs/evidence/teardown.txt)): `terraform
destroy` removed 98 resources in 251 s; an account-wide check found no
instances, VPC, ALB, volumes, Elastic IPs, ECR repository, alarms, dashboards
or SSM parameters with the prefix. Only the S3 bucket is kept, on purpose, to
rebuild with data for the demo; `scripts/teardown.sh` deletes it after
grading.

On 17 December a Learner Lab reset wiped the account, bucket included. The
demo build started from `scripts/bootstrap.sh` and an empty database (demo
events were created through the API); `terraform apply` took 219 s in one pass.
After the recording the platform was destroyed again (98 resources, 358 s)
and the bootstrap bucket was emptied (all versions) and deleted; nothing with
the prefix is left in the account
([teardown-2026-12-17.txt](docs/evidence/teardown-2026-12-17.txt)).

## 14. Reflection

**The hardest problem.** The hardest part was the self-hosted database, and
the main lesson was that "configured" does not mean "working". Two examples.
First, the replica never cloned from the primary: Ubuntu's PostgreSQL package
runs `pg_createcluster` on install, so the data directory already existed and
my bootstrap script skipped `pg_basebackup`. Everything looked healthy until I
checked `pg_stat_replication` and saw no replica. I fixed the script to detect
a fresh, empty cluster and replace it with a base backup, and later added an
alarm for "no streaming replica" so this can never be silent again. Second,
the password policy: I enabled the stock `passwordcheck` module and assumed it
enforced my 14-character minimum, but the drill showed it accepted 13
characters because it has no length setting in PostgreSQL 17. I switched to
the `credcheck` extension and added the same rule to the app and to a CI test,
which later blocked a pull request that lowered the minimum to 8. Both bugs
were found only because I ran drills instead of trusting the configuration,
and the failover drill found a third one (a rebuilt VM could not adopt its old
data directory).

A second group of problems came from the environment rather than the design.
Learner Lab denies IAM role creation, DLM and some S3 calls, so I had to keep
the design but change the mechanism (ADR-005). Working from Windows added two
quiet failures: CRLF line endings broke user data, and scripts committed
without the executable bit made the first CI deploy fail. The CI workflow was
also invalid YAML for a while because of an unquoted colon in a step name, and
GitHub only showed that the workflow did not run, not why.

**What I would do differently.** I would run the drills from the first day,
not after the build, because each drill found a real bug. I would automate
database failover (for example with Patroni) or, for a real product, use RDS
Multi-AZ: the comparison in §7 showed how much work self-hosting adds. With a
regular AWS account I would use GitHub OIDC instead of stored keys, the
least-privilege roles in `docs/iam/`, IRSA for pods and a remote Terraform
state with locking. To stay within the USD 40 budget I would run the platform
on a schedule and keep the rebuild fast, which the 7-minute rebuild shows is
realistic.

**Sources and tools.** AWS documentation (VPC, ALB, EC2, S3, SSM, CloudWatch,
Well-Architected Framework), the Terraform AWS provider documentation, k3s and
Kubernetes documentation, PostgreSQL 17 documentation and the `credcheck`
README, the course materials and the report template. Tools: Terraform, AWS
CLI, Docker, kubectl, `hey` for load tests, GitHub Actions, gitleaks, Trivy and
Mermaid for the diagram.

**AI assistants.** I used Claude Code (Anthropic) as an AI pair programmer
throughout the project. It drafted large parts of the Terraform modules,
shell scripts, Kubernetes manifests and CI workflow, ran commands in my
terminal and lab account with my approval, helped debug the failures above,
and drafted this report from the evidence files. I chose the design within my
variant, approved every change and every action against AWS and GitHub,
reviewed the code and the results, and checked the report against the
evidence. Every number in the report comes from a command that was actually
run and is saved in `docs/evidence/`. I can explain and defend each decision
in the ADRs.
