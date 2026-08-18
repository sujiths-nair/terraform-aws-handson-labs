output "fetched_secret_value" {
  value     = data.aws_secretsmanager_secret_version.demo_secret.secret_string
  sensitive = true
}

output "connection_string" {
  value     = "user:${var.db_password}@ssm-param:${aws_ssm_parameter.app_secret.name}"
  sensitive = true
}