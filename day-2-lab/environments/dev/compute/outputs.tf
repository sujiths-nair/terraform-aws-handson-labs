output "instance_id" {
  value       = module.ec2_instance_single-az.instance_id
  description = "ID of the EC2 instance"
}

output "private_ip" {
  value       = module.ec2_instance_single-az.private_ip
  description = "Private IP of the EC2 instance"
}