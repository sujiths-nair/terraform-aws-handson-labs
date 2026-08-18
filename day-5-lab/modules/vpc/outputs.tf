output "vpc_id" {
  value       = aws_vpc.this.id
  description = "The ID of the VPC"
}

output "igw_id" {
  value       = aws_internet_gateway.this.id
  description = "The ID of the Internet Gateway"
}

output "public_subnet_ids" {
  value       = aws_subnet.public[*].id
  description = "IDs of public subnets"
}

output "private_subnet_ids" {
  value       = aws_subnet.private[*].id
  description = "IDs of private subnets"
}

output "nat_gateway_ids" {
  value       = aws_nat_gateway.this[*].id
  description = "IDs of NAT gateways (empty if disabled)"
}

output "private_workload_sg_id" {
  value       = aws_security_group.private_workload.id
  description = "Base security group ID for private-subnet workloads (EKS nodes, ECS tasks)"
}

output "flow_log_group_name" {
  value       = aws_cloudwatch_log_group.flow_logs.name
  description = "CloudWatch log group receiving VPC flow logs"
}

output "flow_log_group_arn" {
  value       = aws_cloudwatch_log_group.flow_logs.arn
  description = "ARN of the CloudWatch log group receiving VPC flow logs"
}
