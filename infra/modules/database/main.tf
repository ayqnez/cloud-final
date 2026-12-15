terraform {
  required_providers {
    aws = {
      source                = "hashicorp/aws"
      configuration_aliases = [aws.untagged]
    }
  }
}

# Self-hosted PostgreSQL 17: primary in azs[0], streaming replica in azs[1],
# each with a separate encrypted gp3 data volume, private DNS names and daily
# EBS snapshots kept for backup_retention_days.

variable "prefix" {
  type = string
}

variable "region" {
  type = string
}

variable "azs" {
  type = list(string)
}

variable "subnet_ids" {
  description = "DB subnets ordered by zone."
  type        = list(string)
}

variable "security_group_id" {
  type = string
}

variable "vpc_id" {
  type = string
}

variable "app_cidrs" {
  type = list(string)
}

variable "db_cidrs" {
  type = list(string)
}

variable "instance_type" {
  type = string
}

variable "data_volume_gb" {
  type = number
}

variable "instance_profile_name" {
  type = string
}

variable "lab_role_name" {
  type = string
}

variable "param_path" {
  type = string
}

variable "bucket_name" {
  type = string
}

variable "password_min_length" {
  type = number
}

variable "password_require_symbol" {
  type = bool
}

variable "backup_retention_days" {
  type = number
}

variable "db_primary_node" {
  description = "Which node currently serves as primary: primary | replica."
  type        = string
  default     = "primary"
}

variable "use_dlm" {
  type    = bool
  default = false
}

variable "log_retention_days" {
  type = number
}

data "aws_ssm_parameter" "ubuntu" {
  name = "/aws/service/canonical/ubuntu/server/24.04/stable/current/amd64/hvm/ebs-gp3/ami-id"
}

data "aws_iam_role" "lab" {
  count = var.use_dlm ? 1 : 0
  name  = var.lab_role_name
}

locals {
  nodes = {
    primary = { index = 0, name = "${var.prefix}-pg-1" }
    replica = { index = 1, name = "${var.prefix}-pg-2" }
  }
  dns_zone = "${var.prefix}.internal"

  cw_agent_config = jsonencode({
    agent = { metrics_collection_interval = 60 }
    metrics = {
      namespace         = "${var.prefix}/Hosts"
      append_dimensions = { InstanceId = "$${aws:InstanceId}" }
      metrics_collected = {
        mem  = { measurement = ["mem_used_percent"] }
        disk = { measurement = ["used_percent"], resources = ["/", "/var/lib/postgresql"] }
      }
    }
    logs = {
      logs_collected = {
        files = {
          collect_list = [
            { file_path = "/var/log/postgresql/*.log", log_group_name = "/${var.prefix}/postgres", log_stream_name = "{instance_id}" },
            { file_path = "/var/log/club-bootstrap.log", log_group_name = "/${var.prefix}/bootstrap", log_stream_name = "{instance_id}" },
          ]
        }
      }
    }
  })
}

resource "aws_cloudwatch_log_group" "postgres" {
  name              = "/${var.prefix}/postgres"
  retention_in_days = var.log_retention_days
}

resource "aws_ebs_volume" "data" {
  for_each          = local.nodes
  availability_zone = var.azs[each.value.index]
  size              = var.data_volume_gb
  type              = "gp3"
  encrypted         = true
  tags = {
    Name     = "${each.value.name}-data"
    Snapshot = "${var.prefix}-pgdata"
  }
}

resource "aws_instance" "pg" {
  for_each               = local.nodes
  ami                    = data.aws_ssm_parameter.ubuntu.value
  instance_type          = var.instance_type
  subnet_id              = var.subnet_ids[each.value.index]
  vpc_security_group_ids = [var.security_group_id]
  iam_instance_profile   = var.instance_profile_name

  user_data_base64 = base64gzip(templatefile("${path.module}/postgres.sh.tftpl", {
    common = templatefile("${path.module}/../../templates/common.sh.tftpl", {
      region          = var.region
      prefix          = var.prefix
      param_path      = var.param_path
      cw_agent_config = local.cw_agent_config
    })
    # The node named by db_primary_node boots as primary, the other clones it.
    role                    = each.key == var.db_primary_node ? "primary" : "replica"
    node_name               = each.value.name
    primary_host            = "db-primary.${local.dns_zone}"
    bucket                  = var.bucket_name
    volume_serial           = replace(aws_ebs_volume.data[each.key].id, "-", "")
    volume_id               = aws_ebs_volume.data[each.key].id
    retention_days          = var.backup_retention_days
    password_min_length     = var.password_min_length
    password_require_symbol = var.password_require_symbol
    app_cidrs               = var.app_cidrs
    db_cidrs                = var.db_cidrs
    roles_sql               = file("${path.module}/roles.sql")
  }))

  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  root_block_device {
    encrypted   = true
    volume_type = "gp3"
    volume_size = 10
  }

  # A new image or startup script must not silently rebuild a database node.
  lifecycle {
    ignore_changes = [ami, user_data_base64]
  }

  tags = {
    Name   = each.value.name
    Role   = "postgres"
    DbRole = each.key
  }

  depends_on = [aws_cloudwatch_log_group.postgres]
}

resource "aws_volume_attachment" "data" {
  for_each    = local.nodes
  device_name = "/dev/sdf"
  volume_id   = aws_ebs_volume.data[each.key].id
  instance_id = aws_instance.pg[each.key].id
}

# ---- private DNS: the app always connects to db-primary ----
resource "aws_route53_zone" "internal" {
  name = local.dns_zone
  vpc {
    vpc_id = var.vpc_id
  }
}

resource "aws_route53_record" "primary" {
  zone_id = aws_route53_zone.internal.zone_id
  name    = "db-primary.${local.dns_zone}"
  type    = "A"
  ttl     = 30
  # After a failover drill set db_primary_node = "replica" so Terraform agrees
  # with the record that scripts/db-failover.sh already changed.
  records = [aws_instance.pg[var.db_primary_node].private_ip]
}

resource "aws_route53_record" "replica" {
  zone_id = aws_route53_zone.internal.zone_id
  name    = "db-replica.${local.dns_zone}"
  type    = "A"
  ttl     = 30
  records = [aws_instance.pg[var.db_primary_node == "primary" ? "replica" : "primary"].private_ip]
}

# ---- daily snapshots of the data volumes, kept backup_retention_days ----
# Learner Lab denies dlm:CreateLifecyclePolicy; there the DB nodes snapshot
# their own data volume from cron (pg-snapshot.sh). Enable in a real account.
resource "aws_dlm_lifecycle_policy" "pgdata" {
  count              = var.use_dlm ? 1 : 0
  provider           = aws.untagged
  description        = "${var.prefix} PostgreSQL data volume snapshots"
  execution_role_arn = data.aws_iam_role.lab[0].arn
  state              = "ENABLED"

  policy_details {
    resource_types = ["VOLUME"]
    target_tags = {
      Snapshot = "${var.prefix}-pgdata"
    }

    schedule {
      name = "daily-${var.backup_retention_days}d"
      create_rule {
        interval      = 24
        interval_unit = "HOURS"
        times         = ["03:00"]
      }
      retain_rule {
        count = var.backup_retention_days
      }
      copy_tags = true
    }
  }
}

output "primary_host" {
  value = aws_route53_record.primary.fqdn
}

output "replica_host" {
  value = aws_route53_record.replica.fqdn
}

output "instance_ids" {
  value = { for k, i in aws_instance.pg : k => i.id }
}

output "private_ips" {
  value = { for k, i in aws_instance.pg : k => i.private_ip }
}

output "dns_zone_id" {
  value = aws_route53_zone.internal.zone_id
}

output "node_names" {
  value = { for k, n in local.nodes : k => n.name }
}
