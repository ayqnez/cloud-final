# ADR-003: k3s on three fixed nodes, Traefik NodePort behind an ALB

**Status:** accepted, December 2026

## Context
The variant fixes the cluster as `k3s-fixed-3-nodes` and the traffic as
`steady`, with an HPA at 70 % CPU. Learner Lab has no EKS budget and cannot
create the IAM roles the AWS Load Balancer Controller needs.

## Options for topology
1. One server + two agents (chosen).
2. Three servers with embedded etcd: survives one server loss, but with two
   zones one zone always holds two of three members, so losing that zone still
   loses quorum; it also costs more memory on t3.small.

## Options for ingress
1. AWS Load Balancer Controller: needs IAM role/IRSA, not possible here.
2. `type: LoadBalancer` via k3s ServiceLB: exposes node ports publicly.
3. Terraform-managed ALB forwarding to Traefik on NodePort 30080 on every
   node (chosen).

## Decision
`node-1` (server, us-east-1a), `node-2` and `node-3` (agents, us-east-1b), all
t3.small in the private app subnets. The server also runs workloads. Pods
spread across zones and hosts with topology spread constraints, keep a PDB of
one, and scale between 2 and 6 replicas. Traefik (two replicas) is exposed on
NodePort 30080; the ALB health-checks `/readyz` through it. Nodes pull from
ECR with the kubelet credential provider and the instance profile.

## Consequences
- Capacity is fixed. A steady load fits: six pods at 100m CPU request each fit
  easily on three nodes (`docs/evidence/hpa-load-test.txt`).
- A failed node is replaced by Terraform (`terraform apply -replace=...`), not
  by an autoscaling group.
- Losing zone A loses the control plane: running pods in zone B keep serving,
  but nothing is rescheduled until the server is back. Losing zone B moves
  pods to node-1 after the 5-minute eviction timeout
  (`docs/evidence/zone-failure.txt`).
- The ALB targets are registered by Terraform, so a new node must go through
  Terraform, which is how this variant is meant to be operated.
