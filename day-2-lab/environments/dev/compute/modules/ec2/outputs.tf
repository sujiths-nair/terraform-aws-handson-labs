# Check the terraform-aws-modules/ec2-instance/aws outputs page for the exact output names it exposes
output "instance_id" {
  value       = module.ec2_instance.id
  description = "ID of the EC2 instance"
}

output "private_ip" {
  value       = module.ec2_instance.private_ip
  description = "Private IP of the EC2 instance"
}