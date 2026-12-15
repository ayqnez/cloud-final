# Club events on AWS (Learner Lab), variant ci-ayan-kassen-6280.
#
#   internet -> ALB (2 public subnets, HTTPS) -> Traefik NodePort on 3 k3s nodes
#   (app subnets, 2 zones) -> PostgreSQL primary/replica (db subnets, 2 zones)
#   S3 (attachments, backups, deploy bundles), ECR, SSM Parameter Store,
#   CloudWatch (metrics, logs, alarms, dashboard).

locals {
  prefix             = var.resource_prefix
  log_retention_days = var.backup_retention_days
}

module "network" {
  source                = "./modules/network"
  prefix                = local.prefix
  region                = var.region
  azs                   = var.azs
  vpc_cidr              = var.vpc_cidr
  nat_instance_type     = var.nat_instance_type
  instance_profile_name = var.instance_profile_name
}

module "security" {
  source = "./modules/security"
  prefix = local.prefix
  vpc_id = module.network.vpc_id
}

module "storage" {
  source                = "./modules/storage"
  prefix                = local.prefix
  backup_retention_days = var.backup_retention_days
}

module "secrets" {
  source = "./modules/secrets"
  prefix = local.prefix
}

module "database" {
  source = "./modules/database"
  providers = {
    aws          = aws
    aws.untagged = aws.untagged
  }
  prefix                  = local.prefix
  region                  = var.region
  azs                     = var.azs
  vpc_id                  = module.network.vpc_id
  subnet_ids              = module.network.db_subnet_ids
  security_group_id       = module.security.db_sg_id
  app_cidrs               = module.network.app_cidrs
  db_cidrs                = module.network.db_cidrs
  instance_type           = var.db_instance_type
  data_volume_gb          = var.db_data_volume_gb
  instance_profile_name   = var.instance_profile_name
  lab_role_name           = var.lab_role_name
  db_primary_node         = var.db_primary_node
  param_path              = module.secrets.path
  bucket_name             = module.storage.bucket_name
  password_min_length     = var.password_min_length
  password_require_symbol = var.password_require_symbol
  backup_retention_days   = var.backup_retention_days
  log_retention_days      = local.log_retention_days

  # Parameters and the NAT route must exist before the VMs boot.
  depends_on = [module.secrets, module.network]
}

module "cluster" {
  source                  = "./modules/cluster"
  prefix                  = local.prefix
  region                  = var.region
  azs                     = var.azs
  subnet_ids              = module.network.app_subnet_ids
  security_group_id       = module.security.node_sg_id
  instance_type           = var.k3s_instance_type
  instance_profile_name   = var.instance_profile_name
  param_path              = module.secrets.path
  bucket_name             = module.storage.bucket_name
  db_host                 = module.database.primary_host
  app_name                = var.app_name
  app_owner               = var.owner
  password_min_length     = var.password_min_length
  password_require_symbol = var.password_require_symbol
  node_port               = module.security.ingress_node_port
  log_retention_days      = local.log_retention_days

  depends_on = [module.secrets, module.network]
}

module "loadbalancer" {
  source            = "./modules/loadbalancer"
  prefix            = local.prefix
  vpc_id            = module.network.vpc_id
  subnet_ids        = module.network.public_subnet_ids
  security_group_id = module.security.alb_sg_id
  node_port         = module.security.ingress_node_port
  instance_ids      = module.cluster.instance_ids
}

module "monitoring" {
  source         = "./modules/monitoring"
  prefix         = local.prefix
  region         = var.region
  alb_arn_suffix = module.loadbalancer.arn_suffix
  tg_arn_suffix  = module.loadbalancer.target_group_arn_suffix
  cpu_instance_ids = merge(
    module.cluster.instance_ids,
    { for k, id in module.database.instance_ids : "pg-${k}" => id },
  )
  db_node_names      = module.database.node_names
  alert_cpu_pct      = var.alert_cpu_pct
  alert_5xx_per_min  = var.alert_5xx_per_min
  alarm_email        = var.alarm_email
  create_budget      = var.create_budget
  monthly_budget_usd = var.monthly_budget_usd
}
