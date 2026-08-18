module "vpc" {
  source = "git::https://github.developer.myorg.io/myuser/terraform-modules-poc.git//vpc?ref=v0.1.0"

  name                 = "module-in-repo-test"
  azs                  = ["ap-south-1a", "ap-south-1b"]
  private_subnet_cidrs = ["10.0.1.0/24", "10.0.2.0/24"]
  public_subnet_cidrs  = ["10.0.101.0/24", "10.0.102.0/24"]
}
