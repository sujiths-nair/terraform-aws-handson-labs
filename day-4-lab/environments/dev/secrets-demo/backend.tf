terraform {
  backend "s3" {
    bucket       = "myorg-handson-tfstate"
    key          = "dev/security/secrets-demo/terraform.tfstate"
    region       = "ap-south-1"
    encrypt      = true
    use_lockfile = true
  }
}