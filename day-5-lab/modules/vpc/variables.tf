variable "name" {
  type        = string
  description = "Name prefix for all resources"
}

variable "vpc_cidr" {
  type        = string
  description = "CIDR block for the VPC"
  default     = "10.0.0.0/16"

  validation {
    condition     = can(cidrhost(var.vpc_cidr, 0))
    error_message = "vpc_cidr must be a valid CIDR block, e.g. 10.0.0.0/16."
  }
}

variable "azs" {
  type        = list(string)
  description = "Availability zones to spread subnets across"
}

variable "private_subnet_cidrs" {
  type        = list(string)
  description = "CIDRs for private subnets, one per AZ"
}

variable "public_subnet_cidrs" {
  type        = list(string)
  description = "CIDRs for public subnets, one per AZ"
}

variable "enable_nat_gateway" {
  type        = bool
  default     = true
  description = "Whether to provision NAT gateways for private subnet egress"
}

variable "single_nat_gateway" {
  type        = bool
  default     = false
  description = "Use one shared NAT gateway (cost-optimized, non-HA) vs one per AZ (HA, higher cost)"
}

variable "tags" {
  type        = map(string)
  default     = {}
  description = "Common tags applied to all resources"
}
