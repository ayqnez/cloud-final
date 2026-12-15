# One VPC over two zones, three tiers per zone (six subnets), one NAT instance
# (ADR-001) and network ACLs as the second layer behind the security groups.

locals {
  tiers = {
    public = 0
    app    = 10
    db     = 20
  }
  subnets = merge([
    for tier, base in local.tiers : {
      for i, az in var.azs : "${tier}-${substr(az, -1, 1)}" => {
        tier = tier
        az   = az
        cidr = cidrsubnet(var.vpc_cidr, 8, base + i)
      }
    }
  ]...)
}

resource "aws_vpc" "this" {
  cidr_block           = var.vpc_cidr
  enable_dns_hostnames = true
  enable_dns_support   = true
  tags                 = { Name = "${var.prefix}-vpc" }
}

# The default security group of the VPC denies everything.
resource "aws_default_security_group" "default" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = "${var.prefix}-default-deny" }
}

resource "aws_subnet" "this" {
  for_each                = local.subnets
  vpc_id                  = aws_vpc.this.id
  cidr_block              = each.value.cidr
  availability_zone       = each.value.az
  map_public_ip_on_launch = false
  tags = {
    Name = "${var.prefix}-${each.key}"
    Tier = each.value.tier
  }
}

resource "aws_internet_gateway" "this" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = "${var.prefix}-igw" }
}

# ---------------- NAT instance (ADR-001) ----------------

data "aws_ssm_parameter" "al2023" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

resource "aws_security_group" "nat" {
  name        = "${var.prefix}-nat"
  description = "NAT instance: forwards traffic from private subnets only"
  vpc_id      = aws_vpc.this.id

  ingress {
    description = "Traffic from the VPC to be translated"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = [var.vpc_cidr]
  }

  egress {
    description = "Internet egress for private subnets (packages, AWS APIs)"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = { Name = "${var.prefix}-nat" }
}

resource "aws_instance" "nat" {
  ami                         = data.aws_ssm_parameter.al2023.value
  instance_type               = var.nat_instance_type
  subnet_id                   = aws_subnet.this["public-${substr(var.azs[0], -1, 1)}"].id
  vpc_security_group_ids      = [aws_security_group.nat.id]
  associate_public_ip_address = true
  source_dest_check           = false
  iam_instance_profile        = var.instance_profile_name
  user_data_replace_on_change = true

  # nftables masquerade; rules and forwarding survive the stop/start that
  # Learner Lab does at the end of every session.
  user_data = <<-EOF
    #!/bin/bash
    set -euxo pipefail
    echo 'net.ipv4.ip_forward = 1' > /etc/sysctl.d/90-nat.conf
    sysctl -p /etc/sysctl.d/90-nat.conf
    command -v nft || dnf install -y --setopt=install_weak_deps=False nftables
    IFACE=$(ip route show default | awk '{print $5}')
    cat > /etc/sysconfig/nftables.conf <<NFT
    table ip nat {
      chain postrouting {
        type nat hook postrouting priority srcnat; policy accept;
        oifname "$IFACE" ip saddr ${var.vpc_cidr} masquerade
      }
    }
    NFT
    systemctl enable nftables
    systemctl restart nftables
    nft list ruleset
  EOF

  metadata_options {
    http_tokens = "required"
  }

  root_block_device {
    encrypted   = true
    volume_type = "gp3"
  }

  tags = { Name = "${var.prefix}-nat" }
}

# ---------------- Route tables ----------------

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.this.id
  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.this.id
  }
  tags = { Name = "${var.prefix}-rt-public" }
}

resource "aws_route_table" "private" {
  vpc_id = aws_vpc.this.id
  route {
    cidr_block           = "0.0.0.0/0"
    network_interface_id = aws_instance.nat.primary_network_interface_id
  }
  tags = { Name = "${var.prefix}-rt-private" }
}

resource "aws_route_table_association" "this" {
  for_each       = local.subnets
  subnet_id      = aws_subnet.this[each.key].id
  route_table_id = each.value.tier == "public" ? aws_route_table.public.id : aws_route_table.private.id
}

# Free gateway endpoint: S3 traffic (backups, attachments, ECR layers) skips the NAT.
resource "aws_vpc_endpoint" "s3" {
  vpc_id            = aws_vpc.this.id
  service_name      = "com.amazonaws.${var.region}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = [aws_route_table.private.id, aws_route_table.public.id]
  tags              = { Name = "${var.prefix}-s3-endpoint" }
}

# ---------------- Network ACLs (second layer) ----------------

locals {
  tier_subnet_ids = { for tier in keys(local.tiers) : tier => [for k, s in local.subnets : aws_subnet.this[k].id if s.tier == tier] }
  app_cidrs       = [for k, s in local.subnets : s.cidr if s.tier == "app"]
  db_cidrs        = [for k, s in local.subnets : s.cidr if s.tier == "db"]
}

# Public tier: HTTP/HTTPS from anywhere, anything from inside the VPC, and
# return traffic on ephemeral ports.
resource "aws_network_acl" "public" {
  vpc_id     = aws_vpc.this.id
  subnet_ids = local.tier_subnet_ids["public"]

  ingress {
    rule_no    = 100
    action     = "allow"
    protocol   = "tcp"
    from_port  = 80
    to_port    = 80
    cidr_block = "0.0.0.0/0"
  }
  ingress {
    rule_no    = 110
    action     = "allow"
    protocol   = "tcp"
    from_port  = 443
    to_port    = 443
    cidr_block = "0.0.0.0/0"
  }
  ingress {
    rule_no    = 120
    action     = "allow"
    protocol   = "-1"
    from_port  = 0
    to_port    = 0
    cidr_block = var.vpc_cidr
  }
  ingress {
    rule_no    = 130
    action     = "allow"
    protocol   = "tcp"
    from_port  = 1024
    to_port    = 65535
    cidr_block = "0.0.0.0/0"
  }
  ingress {
    rule_no    = 140
    action     = "allow"
    protocol   = "udp"
    from_port  = 1024
    to_port    = 65535
    cidr_block = "0.0.0.0/0"
  }
  egress {
    rule_no    = 100
    action     = "allow"
    protocol   = "-1"
    from_port  = 0
    to_port    = 0
    cidr_block = "0.0.0.0/0"
  }

  tags = { Name = "${var.prefix}-nacl-public" }
}

# App tier: only traffic from the VPC, plus return traffic from the internet
# (through the NAT) on ephemeral ports.
resource "aws_network_acl" "app" {
  vpc_id     = aws_vpc.this.id
  subnet_ids = local.tier_subnet_ids["app"]

  ingress {
    rule_no    = 100
    action     = "allow"
    protocol   = "-1"
    from_port  = 0
    to_port    = 0
    cidr_block = var.vpc_cidr
  }
  ingress {
    rule_no    = 110
    action     = "allow"
    protocol   = "tcp"
    from_port  = 1024
    to_port    = 65535
    cidr_block = "0.0.0.0/0"
  }
  ingress {
    rule_no    = 120
    action     = "allow"
    protocol   = "udp"
    from_port  = 1024
    to_port    = 65535
    cidr_block = "0.0.0.0/0"
  }
  egress {
    rule_no    = 100
    action     = "allow"
    protocol   = "-1"
    from_port  = 0
    to_port    = 0
    cidr_block = "0.0.0.0/0"
  }

  tags = { Name = "${var.prefix}-nacl-app" }
}

# DB tier: PostgreSQL only from the app and db subnets. Port 5432 is denied
# from everywhere else *before* the ephemeral-port rule, which would otherwise
# include it. The public tier can never reach the database.
resource "aws_network_acl" "db" {
  vpc_id     = aws_vpc.this.id
  subnet_ids = local.tier_subnet_ids["db"]

  dynamic "ingress" {
    for_each = { for i, c in concat(local.app_cidrs, local.db_cidrs) : i => c }
    content {
      rule_no    = 100 + ingress.key * 10
      action     = "allow"
      protocol   = "tcp"
      from_port  = 5432
      to_port    = 5432
      cidr_block = ingress.value
    }
  }
  ingress {
    rule_no    = 190
    action     = "deny"
    protocol   = "tcp"
    from_port  = 5432
    to_port    = 5432
    cidr_block = "0.0.0.0/0"
  }
  dynamic "ingress" {
    for_each = { for i, c in local.db_cidrs : i => c }
    content {
      rule_no    = 200 + ingress.key * 10
      action     = "allow"
      protocol   = "-1"
      from_port  = 0
      to_port    = 0
      cidr_block = ingress.value
    }
  }
  ingress {
    rule_no    = 300
    action     = "allow"
    protocol   = "tcp"
    from_port  = 1024
    to_port    = 65535
    cidr_block = "0.0.0.0/0"
  }
  ingress {
    rule_no    = 310
    action     = "allow"
    protocol   = "udp"
    from_port  = 1024
    to_port    = 65535
    cidr_block = "0.0.0.0/0"
  }
  egress {
    rule_no    = 100
    action     = "allow"
    protocol   = "-1"
    from_port  = 0
    to_port    = 0
    cidr_block = "0.0.0.0/0"
  }

  tags = { Name = "${var.prefix}-nacl-db" }
}
