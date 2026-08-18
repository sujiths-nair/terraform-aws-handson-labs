output "vpc_id" {
  value       = aws_vpc.this.id
  description = "The ID of the VPC"
}

output "private_subnet_ids" {
  value       = aws_subnet.private[*].id
  description = "IDs of private subnets"
}

output "public_subnet_ids" {
  value       = aws_subnet.public[*].id
  description = "IDs of public subnets"
}

output "nat_gateway_ids" {
  value       = aws_nat_gateway.this[*].id
  description = "IDs of NAT gateways (empty if disabled)"
}