terraform {
  backend "s3" {
    bucket       = "myorg-handson-tfstate"
    key          = "dev/day5-networking/terraform.tfstate"
    region       = "ap-south-1"
    encrypt      = true
    use_lockfile = true
  }
}

provider "aws" {
  region = "ap-south-1"
}
