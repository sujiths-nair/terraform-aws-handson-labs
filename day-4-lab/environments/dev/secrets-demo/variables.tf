variable "secret_name" {
  description = "Name of the Secrets Manager secret created via AWS CLI before apply"
  type        = string
  default     = "test/tf-secret"
}

variable "db_password" {
  description = "Simulated sensitive input — demonstrates sensitive=true's actual scope"
  type        = string
  sensitive   = true
}