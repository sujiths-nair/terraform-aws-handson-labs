resource "aws_s3_bucket" "demo" {
  bucket = "tf-workspace-demo-${terraform.workspace}-ssn"

  tags = {
    Workspace = terraform.workspace
    Purpose   = "workspace-practice"
  }
}

output "bucket_name" {
  value = aws_s3_bucket.demo.bucket
}

output "current_workspace" {
  value = terraform.workspace
}