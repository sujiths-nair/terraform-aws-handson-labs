terraform {
  backend "s3" {
    bucket       = "myorg-handson-tfstate"
    key          = "dev/networking/terraform.tfstate"
    use_lockfile = true # newer alternative to DynamoDB locking
    region       = "ap-south-1"
    encrypt      = true
  }
}