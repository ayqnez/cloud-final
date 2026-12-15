# No output exposes a secret: passwords stay in SSM Parameter Store.

output "app_url" {
  value = "https://${module.loadbalancer.dns_name}"
}

output "subnet_plan" {
  value = module.network.subnet_plan
}

output "ecr_repository_url" {
  value = module.storage.ecr_repository_url
}

output "bucket_name" {
  value = module.storage.bucket_name
}

output "k3s_server_instance_id" {
  description = "Target for SSM Session Manager and the CI deploy command."
  value       = module.cluster.server_instance_id
}

output "k3s_instance_ids" {
  value = module.cluster.instance_ids
}

output "db_instance_ids" {
  value = module.database.instance_ids
}

output "db_primary_host" {
  value = module.database.primary_host
}

output "db_dns_zone_id" {
  value = module.database.dns_zone_id
}

output "ssm_parameter_path" {
  value = module.secrets.path
}

output "dashboard" {
  value = "https://${var.region}.console.aws.amazon.com/cloudwatch/home?region=${var.region}#dashboards:name=${module.monitoring.dashboard_name}"
}
