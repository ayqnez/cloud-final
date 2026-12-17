# Drill evidence (AWS Learner Lab, us-east-1, 15 and 17 December 2026)

Raw command output captured during the drills. Times are UTC. No secrets:
passwords never leave SSM Parameter Store, and the only literal passwords
below are throw-away test values for roles that are dropped straight away.

| File | What it shows | Result |
|---|---|---|
| [db-roles.txt](db-roles.txt) | `app_ro` and `app_rw` from a pod in the app tier: allowed and denied operations, TLS of app connections | `app_ro` cannot write; `app_rw` cannot create roles or databases, drop the database or change settings; app connections use TLS 1.3 |
| [db-password-policy.txt](db-password-policy.txt) | Server-side password policy (credcheck) and `pg_hba` restrictions | Shorter than 14 characters, no digit, letters only or containing the user name is rejected; 14 characters without a symbol is accepted (variant); app roles and non-TLS connections from the DB tier are refused |
| [db-restore.txt](db-restore.txt) | Restore of the newest 15-minute `pg_dump` from S3 into a fresh database | 2.4 s against an RTO of 1 h; restored rows match production |
| [hpa-load-test.txt](hpa-load-test.txt) | 6-minute steady load through the ALB and the HPA reaction | 34 816 × HTTP 200, p95 0.25 s; HPA scaled 2 → 6 pods in about 20 s and back down after the load |
| [zone-failure.txt](zone-failure.txt) | Both k3s nodes in `us-east-1b` stopped for 7 minutes while a client keeps calling the API | 399 of 408 requests OK; 9 failures within the first 45 s, then zone A served everything; pod rescheduled after 300 s |
| [self-healing.txt](self-healing.txt) | Deleted app pod, then node-3 replaced with `terraform apply -replace` | Pod back in 20 s with no errors; node Ready again 149 s after apply; 3 timeouts while the ALB still targeted the removed node |
| [network-reachability.txt](network-reachability.txt) | PostgreSQL and the NodePort tested from the public tier and the internet; public IPs; 0.0.0.0/0 rules | DB and NodePort blocked from the public tier; only the NAT has a public IP; only ALB 80/443 open to the internet |
| [rebuild-from-scratch.txt](rebuild-from-scratch.txt) | `terraform destroy` of the whole stack, `apply` from an empty state, app redeployed, DB restored from S3 | Destroy 347 s, apply 195 s in one pass; serving restored data 6 min 53 s after apply started (RTO 1 h); 12/12 alarms OK |
| [screenshots/](screenshots/) | CloudWatch dashboard widgets rendered with `get-metric-widget-image` (same graphs as the console) | ALB requests/5xx, latency, target health, CPU and memory per VM (last 25 min after the rebuild, 90 s load at 49 rps); replication and connections over 3 h show the failover at 16:18 and the rebuild at 17:23 |
| [logs-insights-trace.txt](logs-insights-trace.txt) | Saved Logs Insights query run for one `request_id` | The request is found with node, method, path, status 201 and 8.3 ms |
| [screenshots/08-learner-lab-spend.png](screenshots/08-learner-lab-spend.png) | Learner Lab spend counter at the end of the day | USD 13.1 of 50 used (USD 12.9 in the morning; the counter lags 8-12 h, so most of the day's spend is not in it yet) |
| [teardown.txt](teardown.txt) | `terraform destroy` and a check of every resource type in the account afterwards | 98 resources destroyed in 251 s; nothing left except the S3 bucket kept on purpose for the demo rebuild |
| [ci-blocked-run.txt](ci-blocked-run.txt) | PR that lowers the password minimum from 14 to 8 | CI run #12 red at the password-policy test; image and deploy skipped; PR closed unmerged; screenshot [09-ci-blocked-pr.png](screenshots/09-ci-blocked-pr.png) |
| [ci-deploy.txt](ci-deploy.txt) | First GitHub Actions deploy: build, scan, push to ECR, SSM rollout | Run #11 green in 2m25s; version 6cb6297 live; no 5xx at the ALB during the rollout |
| [db-failover.txt](db-failover.txt) | Primary hard-stopped under continuous writes, replica promoted with `scripts/db-failover.sh`, old primary rebuilt as replica | Writes back after 139 s including 60 s detection (RTO 1 h); 0 of 48 acknowledged writes lost (RPO 15 min); streaming replication restored |
| [linux-hardening.txt](linux-hardening.txt) | 17 Dec: `systemctl status`, `ss -tulpn`, sshd state and service users on node-1 and the DB primary, before and after a fix, then on a node rebuilt from the template | Found sshd socket-activated on port 22; disabled in the startup template; afterwards only k3s, PostgreSQL and loopback listeners; PostgreSQL runs as `postgres` |
| [rollback.txt](rollback.txt) | 17 Dec: bad release (non-existent image), then rollback from the CI `rollback` job | Old pods kept serving during `ImagePullBackOff`; CI run #23 rolled back through SSM in 23 s; history shows revision 6 `bad release` → 7 |
| [presigned-expiry.txt](presigned-expiry.txt) | 17 Dec: the same presigned attachment URL fetched at once and after 5 minutes | 200 at once; 403 `Request has expired` after 300 s; unsigned access 403 |
| [screenshots/10-pods-hpa-replicas.png](screenshots/10-pods-hpa-replicas.png), [11-pod-restarts.png](screenshots/11-pod-restarts.png) | 17 Dec: new pod-level dashboard widgets during a 3-minute load | Ready pods and HPA replicas 2 → 6 → 2; no pod restarts |
| [teardown-2026-12-17.txt](teardown-2026-12-17.txt) | 17 Dec: `terraform destroy` after the demo recording and an account check | 98 resources destroyed in 358 s, then the bootstrap S3 bucket deleted; nothing left with the prefix |
