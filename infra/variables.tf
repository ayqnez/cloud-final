# Every variant value lives in terraform.tfvars; nothing in it is secret.

variable "region" {
  type    = string
  default = "us-east-1"
}

variable "azs" {
  description = "Two availability zones used by every tier."
  type        = list(string)
  default     = ["us-east-1a", "us-east-1b"]
  validation {
    condition     = length(var.azs) == 2
    error_message = "The design uses exactly two zones."
  }
}

variable "resource_prefix" {
  type = string
}

variable "app_name" {
  type = string
}

variable "owner" {
  type = string
}

variable "vpc_cidr" {
  type = string
}

variable "traffic_pattern" {
  type = string
}

variable "rpo_minutes" {
  type = number
}

variable "rto_minutes" {
  type = number
}

variable "monthly_budget_usd" {
  type = number
}

variable "db_engine" {
  type = string
  validation {
    condition     = var.db_engine == "postgresql"
    error_message = "This variant uses PostgreSQL."
  }
}

variable "clickhouse_required" {
  type = bool
}

variable "cluster" {
  type = string
}

variable "hpa_cpu_target" {
  type = number
}

variable "password_min_length" {
  type = number
}

variable "password_require_symbol" {
  type = bool
}

variable "alert_cpu_pct" {
  type = number
}

variable "alert_5xx_per_min" {
  type = number
}

variable "backup_retention_days" {
  type = number
}

# ---- sizing ----

variable "k3s_instance_type" {
  type    = string
  default = "t3.small"
}

variable "db_instance_type" {
  type    = string
  default = "t3.micro"
}

variable "nat_instance_type" {
  description = "t3.nano (0.5 GB) runs out of memory during dnf; t3.micro is the smallest that works."
  type        = string
  default     = "t3.micro"
}

variable "db_data_volume_gb" {
  type    = number
  default = 10
}

# ---- Learner Lab ----

variable "instance_profile_name" {
  description = "Learner Lab cannot create IAM roles, so every VM uses this existing profile."
  type        = string
  default     = "LabInstanceProfile"
}

variable "lab_role_name" {
  description = "Existing role used by Data Lifecycle Manager for snapshots."
  type        = string
  default     = "LabRole"
}

variable "create_budget" {
  description = "AWS Budgets is blocked in Learner Lab; set true in a regular account."
  type        = bool
  default     = false
}

variable "alarm_email" {
  description = "Optional e-mail address subscribed to alarm notifications."
  type        = string
  default     = ""
}

variable "db_primary_node" {
  description = "Node serving as PostgreSQL primary (primary | replica). Flip it after scripts/db-failover.sh, then rebuild the old primary with -replace."
  type        = string
  default     = "primary"
  validation {
    condition     = contains(["primary", "replica"], var.db_primary_node)
    error_message = "db_primary_node must be primary or replica."
  }
}
