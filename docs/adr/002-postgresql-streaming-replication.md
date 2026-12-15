# ADR-002: PostgreSQL 17 on VMs with async streaming replication

**Status:** accepted, December 2026

## Context
The variant requires a self-hosted PostgreSQL (no RDS), an RPO of 15 minutes
and an RTO of 1 hour, with backups kept for 7 days. The database must not run
inside Kubernetes and must be reachable only from the app tier.

## Options
1. Single VM with backups only: RPO 15 min from `pg_dump`, RTO = rebuild + restore.
2. Primary + async streaming replica in the other zone, manual/scripted failover.
3. Primary + synchronous replica: RPO 0, but every commit waits for the other
   zone and the primary stalls when the replica is down.
4. Patroni/etcd cluster: automatic failover, but three more components to run
   and explain on t3.micro VMs.

## Decision
Option 2. `pg-1` (us-east-1a) is primary and `pg-2` (us-east-1b) streams from
it over TLS as `replicator`. The app connects to `db-primary.<prefix>.internal`
(Route 53 private zone, TTL 30 s). `scripts/db-failover.sh` fences the old
primary (stops the VM), promotes the replica, repoints the record and restarts
the pods. Terraform's `db_primary_node` decides which node boots as primary, so
the old primary is rebuilt as the new replica with one `-replace`.

Backups on top of replication:
- `pg_dump -Fc` every 15 minutes to S3 (`backups/`, lifecycle 7 days), only
  from whichever node is primary;
- daily EBS snapshots of each data volume, pruned after 7 days.

Password policy is enforced in the server with `credcheck` (14 characters,
digit, upper and lower case, no user name, symbol optional).

## Consequences
- RPO: replication lag is normally below a second; the worst case without the
  replica is the 15-minute dump interval, which meets the variant.
- RTO: failover is a script run by the operator, measured in
  `docs/evidence/db-failover.txt`; a restore from dump takes seconds at this
  size (`docs/evidence/db-restore.txt`).
- Failover is not automatic. Alarms on replication lag and on "no streaming
  replica" tell the operator when the standby is not usable.
- We own patching, upgrades, backups and tuning that RDS would do for us. See
  the report's managed-vs-self-hosted comparison.
