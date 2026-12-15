# Security groups chained by reference, never by CIDR:
#   internet --80/443--> alb --30080 (Traefik NodePort)--> k3s nodes --5432--> db
# No security group opens SSH: administration goes through SSM Session Manager.

variable "prefix" {
  type = string
}

variable "vpc_id" {
  type = string
}

variable "ingress_node_port" {
  type    = number
  default = 30080
}

resource "aws_security_group" "alb" {
  name        = "${var.prefix}-alb"
  description = "Public load balancer"
  vpc_id      = var.vpc_id
  tags        = { Name = "${var.prefix}-alb" }
}

resource "aws_security_group" "node" {
  name        = "${var.prefix}-k3s-node"
  description = "k3s nodes (app tier)"
  vpc_id      = var.vpc_id
  tags        = { Name = "${var.prefix}-k3s-node" }
}

resource "aws_security_group" "db" {
  name        = "${var.prefix}-db"
  description = "Self-hosted PostgreSQL (db tier)"
  vpc_id      = var.vpc_id
  tags        = { Name = "${var.prefix}-db" }
}

# ---- ALB ----
resource "aws_vpc_security_group_ingress_rule" "alb_http" {
  security_group_id = aws_security_group.alb.id
  description       = "HTTP from the internet (redirected to HTTPS)"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
}

resource "aws_vpc_security_group_ingress_rule" "alb_https" {
  security_group_id = aws_security_group.alb.id
  description       = "HTTPS from the internet"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
}

resource "aws_vpc_security_group_egress_rule" "alb_to_nodes" {
  security_group_id            = aws_security_group.alb.id
  description                  = "Forward to the ingress NodePort on k3s nodes"
  referenced_security_group_id = aws_security_group.node.id
  ip_protocol                  = "tcp"
  from_port                    = var.ingress_node_port
  to_port                      = var.ingress_node_port
}

# ---- k3s nodes ----
resource "aws_vpc_security_group_ingress_rule" "node_from_alb" {
  security_group_id            = aws_security_group.node.id
  description                  = "Ingress NodePort from the ALB only"
  referenced_security_group_id = aws_security_group.alb.id
  ip_protocol                  = "tcp"
  from_port                    = var.ingress_node_port
  to_port                      = var.ingress_node_port
}

resource "aws_vpc_security_group_ingress_rule" "node_from_node" {
  security_group_id            = aws_security_group.node.id
  description                  = "Cluster traffic between nodes (API 6443, kubelet 10250, flannel 8472/udp)"
  referenced_security_group_id = aws_security_group.node.id
  ip_protocol                  = "-1"
}

resource "aws_vpc_security_group_egress_rule" "node_all" {
  security_group_id = aws_security_group.node.id
  description       = "Egress via NAT (ECR, SSM, packages) and to the DB"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}

# ---- PostgreSQL ----
resource "aws_vpc_security_group_ingress_rule" "db_from_nodes" {
  security_group_id            = aws_security_group.db.id
  description                  = "PostgreSQL from the app tier only"
  referenced_security_group_id = aws_security_group.node.id
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
}

resource "aws_vpc_security_group_ingress_rule" "db_replication" {
  security_group_id            = aws_security_group.db.id
  description                  = "Streaming replication between primary and replica"
  referenced_security_group_id = aws_security_group.db.id
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
}

resource "aws_vpc_security_group_egress_rule" "db_all" {
  security_group_id = aws_security_group.db.id
  description       = "Egress via NAT (packages, SSM) and S3 endpoint (backups)"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}

output "alb_sg_id" {
  value = aws_security_group.alb.id
}

output "node_sg_id" {
  value = aws_security_group.node.id
}

output "db_sg_id" {
  value = aws_security_group.db.id
}

output "ingress_node_port" {
  value = var.ingress_node_port
}
