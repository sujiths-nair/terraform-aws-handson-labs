data "aws_secretsmanager_secret_version" "demo_secret" {
  secret_id = var.secret_name
}

# Cheap, real resource that consumes a sensitive value — lets you inspect
# how it lands in state, without provisioning something like RDS.
resource "aws_ssm_parameter" "app_secret" {
  name  = "/handson/day4/app-secret"
  type  = "SecureString"
  value = var.db_password
}