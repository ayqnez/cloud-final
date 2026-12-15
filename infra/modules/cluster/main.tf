# k3s-fixed-3-nodes: one server and two agents spread over two zones.
# Capacity is fixed (steady traffic); pods scale with the HPA, and a failed
# node is replaced by re-applying Terraform (terraform apply -replace=...).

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
  description = "App subnets ordered by zone."
  type        = list(string)
}

variable "security_group_id" {
  type = string
}

variable "instance_type" {
  type = string
}

variable "instance_profile_name" {
  type = string
}

variable "param_path" {
  type = string
}

variable "bucket_name" {
  type = string
}

variable "db_host" {
  type = string
}

variable "app_name" {
  type = string
}

variable "app_owner" {
  type = string
}

variable "password_min_length" {
  type = number
}

variable "password_require_symbol" {
  type = bool
}

variable "node_port" {
  type = number
}

variable "log_retention_days" {
  type = number
}

variable "k3s_channel" {
  type    = string
  default = "v1.32"
}

variable "ecr_provider_version" {
  description = "Newest ecr-credential-provider published on artifacts.k8s.io."
  type        = string
  default     = "v1.31.0"
}

data "aws_ssm_parameter" "ubuntu" {
  name = "/aws/service/canonical/ubuntu/server/24.04/stable/current/amd64/hvm/ebs-gp3/ami-id"
}

locals {
  # node-1 (server) in zone A; node-2 and node-3 (agents) in zone B.
  nodes = {
    "node-1" = { kind = "server", zone_index = 0 }
    "node-2" = { kind = "agent", zone_index = 1 }
    "node-3" = { kind = "agent", zone_index = 1 }
  }

  cw_agent_config = jsonencode({
    agent = { metrics_collection_interval = 60 }
    metrics = {
      namespace         = "${var.prefix}/Hosts"
      append_dimensions = { InstanceId = "$${aws:InstanceId}" }
      metrics_collected = {
        mem  = { measurement = ["mem_used_percent"] }
        disk = { measurement = ["used_percent"], resources = ["/"] }
      }
    }
    logs = {
      logs_collected = {
        files = {
          collect_list = [
            { file_path = "/var/log/pods/club-events_*/*/*.log", log_group_name = "/${var.prefix}/app", log_stream_name = "{instance_id}" },
            { file_path = "/var/log/pods/kube-system_traefik-*/*/*.log", log_group_name = "/${var.prefix}/ingress", log_stream_name = "{instance_id}" },
            { file_path = "/var/log/club-bootstrap.log", log_group_name = "/${var.prefix}/bootstrap", log_stream_name = "{instance_id}" },
          ]
        }
      }
    }
  })

  common = templatefile("${path.module}/../../templates/common.sh.tftpl", {
    region          = var.region
    prefix          = var.prefix
    param_path      = var.param_path
    cw_agent_config = local.cw_agent_config
  })

  template_vars = {
    common                  = local.common
    node_port               = var.node_port
    k3s_channel             = var.k3s_channel
    ecr_provider_version    = var.ecr_provider_version
    app_name                = var.app_name
    app_owner               = var.app_owner
    db_host                 = var.db_host
    bucket                  = var.bucket_name
    password_min_length     = var.password_min_length
    password_require_symbol = var.password_require_symbol
  }
}

resource "aws_cloudwatch_log_group" "this" {
  for_each          = toset(["app", "ingress", "bootstrap"])
  name              = "/${var.prefix}/${each.key}"
  retention_in_days = var.log_retention_days
}

resource "aws_instance" "server" {
  ami                         = data.aws_ssm_parameter.ubuntu.value
  instance_type               = var.instance_type
  subnet_id                   = var.subnet_ids[0]
  vpc_security_group_ids      = [var.security_group_id]
  iam_instance_profile        = var.instance_profile_name
  user_data_replace_on_change = true

  user_data_base64 = base64gzip(templatefile("${path.module}/k3s.sh.tftpl", merge(local.template_vars, {
    kind      = "server"
    node_name = "${var.prefix}-node-1"
    zone      = var.azs[0]
    server_ip = ""
  })))

  # Hop limit 2 lets pods use the instance profile for S3 (Learner Lab has no
  # IRSA / pod identity). Documented as an accepted risk in the report.
  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
  }

  root_block_device {
    encrypted   = true
    volume_type = "gp3"
    volume_size = 20
  }

  lifecycle {
    ignore_changes = [ami]
  }

  tags = {
    Name    = "${var.prefix}-node-1"
    Role    = "k3s-server"
    K3sNode = "node-1"
  }

  depends_on = [aws_cloudwatch_log_group.this]
}

resource "aws_instance" "agent" {
  for_each                    = { for k, v in local.nodes : k => v if v.kind == "agent" }
  ami                         = data.aws_ssm_parameter.ubuntu.value
  instance_type               = var.instance_type
  subnet_id                   = var.subnet_ids[each.value.zone_index]
  vpc_security_group_ids      = [var.security_group_id]
  iam_instance_profile        = var.instance_profile_name
  user_data_replace_on_change = true

  user_data_base64 = base64gzip(templatefile("${path.module}/k3s.sh.tftpl", merge(local.template_vars, {
    kind      = "agent"
    node_name = "${var.prefix}-${each.key}"
    zone      = var.azs[each.value.zone_index]
    server_ip = aws_instance.server.private_ip
  })))

  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
  }

  root_block_device {
    encrypted   = true
    volume_type = "gp3"
    volume_size = 20
  }

  lifecycle {
    ignore_changes = [ami]
  }

  tags = {
    Name    = "${var.prefix}-${each.key}"
    Role    = "k3s-agent"
    K3sNode = each.key
  }

  depends_on = [aws_cloudwatch_log_group.this]
}

output "server_instance_id" {
  value = aws_instance.server.id
}

output "instance_ids" {
  value = merge({ "node-1" = aws_instance.server.id }, { for k, i in aws_instance.agent : k => i.id })
}
