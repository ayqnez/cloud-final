# Drill evidence (AWS Learner Lab, us-east-1, 15 December 2026)

Raw command output captured during the drills. Times are UTC. No secrets:
passwords never leave SSM Parameter Store, and the only literal passwords
below are throw-away test values for roles that are dropped straight away.

| File | What it shows | Result |
|---|---|---|
| [db-roles.txt](db-roles.txt) | `app_ro` and `app_rw` from a pod in the app tier: allowed and denied operations, TLS of app connections | `app_ro` cannot write; `app_rw` cannot create roles or databases, drop the database or change settings; app connections use TLS 1.3 |
| [db-password-policy.txt](db-password-policy.txt) | Server-side password policy (credcheck) and `pg_hba` restrictions | Shorter than 14 characters, no digit, letters only or containing the user name is rejected; 14 characters without a symbol is accepted (variant); app roles and non-TLS connections from the DB tier are refused |
| [db-restore.txt](db-restore.txt) | Restore of the newest 15-minute `pg_dump` from S3 into a fresh database | 2.4 s against an RTO of 1 h; restored rows match production |
| [hpa-load-test.txt](hpa-load-test.txt) | 6-minute steady load through the ALB and the HPA reaction | 34 816 × HTTP 200, p95 0.25 s; HPA scaled 2 → 6 pods in about 20 s and back down after the load |
| [zone-failure.txt](zone-failure.txt) | Both k3s nodes in `us-east-1b` stopped while a client keeps calling the API | See file |
| [db-failover.txt](db-failover.txt) | Primary hard-stopped under continuous writes, replica promoted with `scripts/db-failover.sh` | See file |
