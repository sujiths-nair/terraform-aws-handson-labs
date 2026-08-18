variable "github_repo_slug" {
  description = "GitHub repo allowed to assume this role, e.g. \"myuser/terraform-modules-poc\""
  type        = string
}

variable "github_branch" {
  description = "Branch allowed to assume the role"
  type        = string
  default     = "main"
}