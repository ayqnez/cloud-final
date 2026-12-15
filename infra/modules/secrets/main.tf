# Generated credentials stored as SSM SecureString parameters (Secrets Manager
# is not available in Learner Lab). VMs read them at boot with their instance
# profile; the deploy script turns them into a Kubernetes Secret.
# The values also live in the local Terraform state, which is never committed.

variable "prefix" {
  type = string
}

locals {
  path = "/${var.prefix}"
  # PostgreSQL roles: >= 14 characters, letters and digits (the variant does
  # not require a symbol, and alphanumerics avoid quoting problems in URLs).
  db_roles = ["postgres", "admin", "app_rw", "app_ro", "replicator"]
}

resource "random_password" "db" {
  for_each    = toset(local.db_roles)
  length      = 32
  special     = false
  min_upper   = 2
  min_lower   = 2
  min_numeric = 2
}

resource "random_password" "secret_key" {
  length  = 64
  special = false
}

resource "random_password" "k3s_token" {
  length  = 48
  special = false
}

resource "aws_ssm_parameter" "db" {
  for_each = random_password.db
  name     = "${local.path}/db/${each.key}_password"
  type     = "SecureString"
  value    = each.value.result
}

resource "aws_ssm_parameter" "secret_key" {
  name  = "${local.path}/app/secret_key"
  type  = "SecureString"
  value = random_password.secret_key.result
}

resource "aws_ssm_parameter" "k3s_token" {
  name  = "${local.path}/k3s/token"
  type  = "SecureString"
  value = random_password.k3s_token.result
}

output "path" {
  value = local.path
}

output "parameter_names" {
  value = merge(
    { for k, p in aws_ssm_parameter.db : "db_${k}" => p.name },
    {
      secret_key = aws_ssm_parameter.secret_key.name
      k3s_token  = aws_ssm_parameter.k3s_token.name
    }
  )
}

# Readers use these to make sure parameters exist before the VMs boot.
output "ready" {
  value = [for p in concat(values(aws_ssm_parameter.db), [aws_ssm_parameter.secret_key, aws_ssm_parameter.k3s_token]) : p.version]
}
