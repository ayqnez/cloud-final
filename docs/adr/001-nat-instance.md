# ADR-001: One NAT instance instead of NAT Gateways

**Status:** accepted, December 2026

## Context
The app and DB tiers live in private subnets in two zones and need outbound
internet for packages, the AWS APIs (SSM, ECR, CloudWatch) and k3s images.
The monthly budget is USD 40. A NAT Gateway costs about USD 0.045/h plus data,
roughly USD 33 a month each, so one per zone (USD 66) is over budget and even a
single one would use most of it.

## Options
1. NAT Gateway per zone: managed and highly available, about USD 66/month.
2. One NAT Gateway: about USD 33/month, single-zone dependency anyway.
3. One NAT instance (t3.micro, nftables masquerade): about USD 7.5/month.
4. VPC interface endpoints instead of NAT: about USD 7/month per endpoint and
   per zone, and still no access to Ubuntu or PGDG mirrors.

## Decision
One t3.micro NAT instance in `public-a`, with source/destination check off
and an nftables masquerade rule that persists across reboots. A free S3
gateway endpoint carries backups, attachments and ECR layers off the NAT.
t3.nano was tried first and ran out of memory during `dnf`.

## Consequences
- Outbound traffic from zone B crosses to zone A, and a zone-A outage
  cuts egress for both zones. Inbound user traffic does not use the NAT, so
  the app keeps serving. Only package installs, image pulls of new tags,
  backups to S3 over the internet and SSM access are affected.
- The NAT is a VM we patch ourselves (AL2023, `dnf` updates).
- In a production account with a larger budget this becomes one NAT Gateway
  per zone, a change of one module.
