# Cost estimate vs budget (USD 40 / month)

Region us-east-1, on-demand, 730 h per month. Prices for ELB, public IPv4,
CloudWatch, ECR and Route 53 come from the AWS public price list files
(`pricing.us-east-1.amazonaws.com/offers/v1.0/aws/<service>/current/us-east-1/index.json`,
published 10–14 December 2026); the Price List API itself is blocked in
Learner Lab. EC2 and EBS use the published on-demand rates (t3.small
USD 0.0208/h, t3.micro USD 0.0104/h, t4g.small USD 0.0168/h, t4g.micro
USD 0.0084/h, gp3 USD 0.08/GB-month); enter the same line items in the AWS
Pricing Calculator to reproduce the totals.

## What is running

| Item | Count | Size |
|---|---|---|
| k3s nodes | 3 | t3.small, 20 GB gp3 root |
| PostgreSQL VMs | 2 | t3.micro, 10 GB root + 10 GB data (gp3, encrypted) |
| NAT instance | 1 | t3.micro, 8 GB root |
| Application Load Balancer | 1 | 2 zones, about 1 LCU |
| Public IPv4 | 3 | NAT + one per ALB zone |
| CloudWatch | | 12 alarms, ~13 custom metrics, ~1 GB logs, 1 dashboard (first 3 free) |
| Route 53 private zone, ECR, S3 | | 1 zone, ~1 GB image storage, <1 GB objects |

## Monthly estimate

| Line | A: 24/7 as built | B: 24/7 optimized | C: as built, 176 h/month |
|---|---:|---:|---:|
| k3s nodes | 45.55 | 20.85 | 10.98 |
| PostgreSQL VMs | 15.18 | 12.26 | 3.66 |
| NAT instance | 7.59 | 6.13 | 1.83 |
| EBS gp3 | 8.64 | 6.72 | 2.08 |
| ALB (hours + ~1 LCU) | 22.27 | 22.27 | 5.37 |
| Public IPv4 × 3 | 10.95 | 10.95 | 2.64 |
| CloudWatch alarms, metrics, logs | 5.63 | 5.63 | 5.63 |
| Route 53, ECR, S3 | 0.63 | 0.63 | 0.63 |
| **Total** | **116.44** | **85.44** | **32.82** |
| vs budget 40 | 2.9× over | 2.1× over | fits (82 %) |

- **B** = Graviton (t4g, multi-arch image), Spot for the two k3s agents
  (about 65 % off; the server stays on-demand), 12 GB k3s root disks.
- **C** = the stack as built, created for 8 h on 22 working days and
  destroyed otherwise (`terraform destroy` / `apply`, rebuild measured at
  6 min 53 s in `docs/evidence/rebuild-from-scratch.txt`); only the S3 bucket
  persists.

**Conclusion.** The variant asks for two zones, a replica and three fixed
nodes behind a load balancer with a steady traffic pattern. Running that
24/7 costs about USD 116 a month; the ALB and its public IPv4 addresses alone
(USD 33) almost reach the USD 40 cap, so no instance-level saving makes 24/7
fit. Within the budget the platform runs on a schedule (option C), which the
infrastructure as code makes cheap to do. In a real account with steady
24/7 traffic the right move is to raise the budget to about USD 90 and apply
option B, plus a one-year Compute Savings Plan.

## Optimizations

Done in this build:

1. **NAT instance instead of NAT Gateways** (ADR-001): USD 7.59 instead of
   USD 32.85 per gateway, USD 65.70 for one per zone, plus USD 0.045/GB
   processed.
2. **S3 gateway endpoint** (free): backups, attachments and ECR layers do
   not cross the NAT.
3. **Lifecycle and retention at the variant's 7 days**: S3 `backups/`
   expire after 7 days, logs keep 7 days, ECR keeps the last 15 images,
   snapshots are pruned after 7 days.
4. **Smallest instances that work**: t3.micro for DB and NAT (t3.nano ran out
   of memory), burstable t3 for a steady low load.
5. **Destroy when idle**: the whole stack is rebuilt from code in under
   7 minutes with data restored from S3 (option C).

Next (option B): Graviton instances, Spot k3s agents, smaller root disks,
a Compute Savings Plan for the always-on part.

## Budget alert and actual spend

- `aws_budgets_budget.monthly` (`infra/modules/monitoring/main.tf`) sets a
  USD 40 monthly budget filtered on the `Project` tag, alerting at 80 %
  forecast and 100 % actual to the alarm SNS topic. AWS Budgets is denied in
  Learner Lab, so it sits behind `create_budget = false`; the lab's own
  spend counter is the control used (ADR-005).
- Actual: the Learner Lab counter showed USD 12.9 before this session and
  USD 13.1 at its end (`docs/evidence/screenshots/08-learner-lab-spend.png`).
  The counter lags 8–12 h. By the rates above the stack cost about
  USD 0.16 per hour, so about USD 0.6 for the 3.5 hours it ran on
  15 December.
