# bootstrap/main.tf
# This tiny root module creates the S3 bucket + DynamoDB table that every
# OTHER Terraform root module will use as its backend.
# Run this with LOCAL state only — it's a one-time chicken-and-egg exception.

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

resource "aws_s3_bucket" "tf_state" {
  bucket = "myorg-handson-tfstate"

  # Prevent accidental deletion of the bucket holding all your state
  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket_versioning" "tf_state" {
  bucket = aws_s3_bucket.tf_state.id
  versioning_configuration {
    status = "Enabled" # Lets you roll back a corrupted/overwritten state file
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "tf_state" {
  bucket = aws_s3_bucket.tf_state.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "aws:kms"
    }
    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_public_access_block" "tf_state" {
  bucket                  = aws_s3_bucket.tf_state.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# DynamoDB table for state LOCKING (prevents two engineers running
# `apply` at the same time and corrupting state)
resource "aws_dynamodb_table" "tf_lock" {
  name         = "myorg-handson-tfstate-lock"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "LockID"

  attribute {
    name = "LockID"
    type = "S"
  }

  point_in_time_recovery {
    enabled = true
  }
}