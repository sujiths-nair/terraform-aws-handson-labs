terraform {
  backend "s3" {
    bucket         = "myorg-handson-tfstate"
    key            = "test/database/terraform.tfstate"
    region         = "ap-south-1"
    dynamodb_table = "myorg-handson-tfstate-lock"
    encrypt        = true
  }
}