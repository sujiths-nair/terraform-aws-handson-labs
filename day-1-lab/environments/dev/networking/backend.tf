terraform {
  backend "s3" {
    bucket       = "myorg-handson-tfstate"
    key          = "dev/networking/terraform.tfstate"
    region       = "ap-south-1"
    use_lockfile = true # newer alternative to DynamoDB locking
    encrypt      = true
  }
}