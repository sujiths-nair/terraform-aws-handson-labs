variable "name" {
  type        = string
  description = "Name for the EC2 instance"
}

variable "instance_type" {
  type        = string
  description = "EC2 instance type"
  default     = "t3.micro"
}

variable "subnet_id" {
  type        = string
  description = "Subnet ID to launch the instance in"
}

variable "key_name" {
  type        = string
  description = "SSH key pair name"
  default     = null
}

variable "monitoring" {
  type        = bool
  description = "Enable detailed monitoring"
  default     = false
}

variable "tags" {
  type        = map(string)
  description = "Tags to apply to the instance"
  default     = {}
}