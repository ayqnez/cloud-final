output "vpc_id" {
  value = aws_vpc.this.id
}

output "public_subnet_ids" {
  value = local.tier_subnet_ids["public"]
}

# Ordered by zone (index 0 = azs[0]).
output "app_subnet_ids" {
  value = [for az in var.azs : aws_subnet.this["app-${substr(az, -1, 1)}"].id]
}

output "db_subnet_ids" {
  value = [for az in var.azs : aws_subnet.this["db-${substr(az, -1, 1)}"].id]
}

output "app_cidrs" {
  value = local.app_cidrs
}

output "db_cidrs" {
  value = local.db_cidrs
}

output "subnet_plan" {
  value = { for k, s in local.subnets : k => "${s.cidr} (${s.az})" }
}

output "nat_instance_id" {
  value = aws_instance.nat.id
}
