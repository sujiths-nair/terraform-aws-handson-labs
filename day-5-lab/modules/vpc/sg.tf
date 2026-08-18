resource "aws_security_group" "private_workload" {
  name        = "${var.name}-private-workload-sg"
  description = "Base SG for EKS nodes / ECS tasks in private subnets"
  vpc_id      = aws_vpc.this.id

  egress {
    description = "Allow all outbound (NAT-controlled anyway)"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = merge(var.tags, { Name = "${var.name}-private-workload-sg" })
}

resource "aws_security_group_rule" "allow_intra_vpc" {
  type              = "ingress"
  from_port         = 0
  to_port           = 65535
  protocol          = "tcp"
  cidr_blocks       = [var.vpc_cidr]
  security_group_id = aws_security_group.private_workload.id
  description       = "Allow intra-VPC traffic between workloads"
}
