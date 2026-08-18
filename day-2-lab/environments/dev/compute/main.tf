module "ec2_instance_single-az" {
  source        = "./modules/ec2"
  name          = "ec2_dev-instance"
  instance_type = "t3.medium"
  subnet_id     = "subnet-04ea6263c5627e2d8" # a real subnet ID from your VPC
  tags          = { "Created by" = "Terraform" }
}