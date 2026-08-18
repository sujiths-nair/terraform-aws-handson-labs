variable "name" {
  type        = string
  description = "Name prefix for compute resources"
  default     = "day5-webapp"
}

variable "instance_type" {
  type        = string
  description = "EC2 instance type for the demo web servers"
  default     = "t3.micro"
}

variable "tags" {
  type = map(string)
  default = {
    Environment = "dev"
    ManagedBy   = "terraform"
    Team        = "platform"
  }
}
