module "vpc" {
  source = "../../../modules/vpc"

  name = "my-enterprise-vpc-poc"
  azs  = ["ap-south-1a", "ap-south-1b", "ap-south-1c"]

  public_subnet_cidrs  = ["10.0.0.0/20", "10.0.16.0/20", "10.0.32.0/20"]
  private_subnet_cidrs = ["10.0.128.0/20", "10.0.144.0/20", "10.0.160.0/20"]

  enable_nat_gateway = true
  single_nat_gateway = true # dev = cost-optimized; flip to false to observe the plan diff only, don't apply

  tags = {
    Environment = "dev"
    ManagedBy   = "terraform"
    Team        = "platform"
  }
}
