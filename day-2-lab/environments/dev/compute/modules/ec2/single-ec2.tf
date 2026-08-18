module "ec2_instance" {
  source        = "terraform-aws-modules/ec2-instance/aws"
  version       = "~> 5.0" # pick the major version compatible with your AWS provider (>=5.0,<6.0)
  name          = var.name
  instance_type = var.instance_type
  key_name      = var.key_name
  monitoring    = var.monitoring
  subnet_id     = var.subnet_id
  tags          = var.tags
}