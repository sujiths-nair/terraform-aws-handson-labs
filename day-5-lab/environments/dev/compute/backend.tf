terraform {
  backend "s3" {
    bucket       = "myorg-handson-tfstate"
    key          = "dev/day5-compute/terraform.tfstate"
    region       = "ap-south-1"
    encrypt      = true
    use_lockfile = true
  }
}

provider "aws" {
  region = "ap-south-1"
}
