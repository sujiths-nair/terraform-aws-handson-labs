terraform {
  backend "s3" {
    bucket       = "myorg-handson-tfstate"
    key          = "dev/security/oidc-iam/terraform.tfstate"
    region       = "ap-south-1"
    encrypt      = true
    use_lockfile = true
  }
}