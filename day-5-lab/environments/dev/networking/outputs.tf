output "vpc_id" {
  value = module.vpc.vpc_id
}

output "public_subnet_ids" {
  value = module.vpc.public_subnet_ids
}

output "private_subnet_ids" {
  value = module.vpc.private_subnet_ids
}

output "nat_gateway_ids" {
  value = module.vpc.nat_gateway_ids
}

output "private_workload_sg_id" {
  value = module.vpc.private_workload_sg_id
}

output "flow_log_group_name" {
  value = module.vpc.flow_log_group_name
}
