terraform {
  backend "s3" {
    bucket         = "myorg-handson-tfstate"
    key            = "test/compute/terraform.tfstate"
    region         = "ap-south-1"
    dynamodb_table = "myorg-handson-tfstate-lock"
    encrypt        = true
  }
}