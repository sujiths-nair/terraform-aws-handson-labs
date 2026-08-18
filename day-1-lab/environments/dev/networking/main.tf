terraform {
  required_version = ">= 1.7.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.50"
    }
  }
}

provider "aws" {
  region  = "ap-south-1"
  profile = "personal"
}

resource "aws_s3_bucket" "hello-world" {
  bucket = "hello-from-myuser"
}