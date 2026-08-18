# Pulls vpc_id / subnet IDs / the module's private-workload SG straight
# from the networking component's state — no hardcoded IDs.
data "terraform_remote_state" "networking" {
  backend = "s3"
  config = {
    bucket = "myorg-handson-tfstate"
    key    = "dev/day5-networking/terraform.tfstate"
    region = "ap-south-1"
  }
}

data "aws_ami" "al2023" {
  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = ["al2023-ami-*-x86_64"]
  }
  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

locals {
  vpc_id                 = data.terraform_remote_state.networking.outputs.vpc_id
  public_subnet_ids      = data.terraform_remote_state.networking.outputs.public_subnet_ids
  private_subnet_ids     = data.terraform_remote_state.networking.outputs.private_subnet_ids
  private_workload_sg_id = data.terraform_remote_state.networking.outputs.private_workload_sg_id

  # IMDSv2 (token-based) metadata lookup — public-ipv4 returns empty on the
  # private instance, which is the expected/correct behavior, not a bug.
  user_data = <<-EOF
    #!/bin/bash
    dnf install -y httpd
    TOKEN=$(curl -s -X PUT "http://169.254.169.254/latest/api/token" -H "X-aws-ec2-metadata-token-ttl-seconds: 21600")
    INSTANCE_ID=$(curl -s -H "X-aws-ec2-metadata-token: $TOKEN" http://169.254.169.254/latest/meta-data/instance-id)
    PRIVATE_IP=$(curl -s -H "X-aws-ec2-metadata-token: $TOKEN" http://169.254.169.254/latest/meta-data/local-ipv4)
    PUBLIC_IP=$(curl -s -H "X-aws-ec2-metadata-token: $TOKEN" http://169.254.169.254/latest/meta-data/public-ipv4)
    if [ -z "$PUBLIC_IP" ]; then PUBLIC_IP="N/A (private subnet)"; fi

    cat > /var/www/html/index.html <<HTML
    <html>
    <head><title>Hello from Myuser</title></head>
    <body style="font-family: sans-serif; text-align: center; margin-top: 50px;">
      <h1>Hello from Myuser</h1>
      <p>Instance ID: $INSTANCE_ID</p>
      <p>Private IP: $PRIVATE_IP</p>
      <p>Public IP: $PUBLIC_IP</p>
    </body>
    </html>
    HTML

    systemctl enable httpd
    systemctl start httpd
  EOF
}

# ---------- SECURITY GROUPS ----------

resource "aws_security_group" "alb" {
  name   = "${var.name}-alb-sg"
  vpc_id = local.vpc_id

  ingress {
    description = "HTTP from internet"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = merge(var.tags, { Name = "${var.name}-alb-sg" })
}

# Deliberately open directly to the internet — the point of comparison
# against the ALB-fronted private instance below.
resource "aws_security_group" "public_web" {
  name   = "${var.name}-public-web-sg"
  vpc_id = local.vpc_id

  ingress {
    description = "HTTP from internet - direct instance access"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = merge(var.tags, { Name = "${var.name}-public-web-sg" })
}

# Additive rule on the vpc module's existing private_workload SG — same
# multi-owner pattern the module's own sg.tf uses, just from another root
# module. Only the ALB's SG (not 0.0.0.0/0) may reach the private instance.
resource "aws_security_group_rule" "alb_to_private_web" {
  type                     = "ingress"
  from_port                = 80
  to_port                  = 80
  protocol                 = "tcp"
  source_security_group_id = aws_security_group.alb.id
  security_group_id        = local.private_workload_sg_id
  description              = "Allow ALB to reach the private web instance on port 80"
}

# ---------- EC2 INSTANCES ----------

resource "aws_instance" "public_web" {
  ami                         = data.aws_ami.al2023.id
  instance_type               = var.instance_type
  subnet_id                   = local.public_subnet_ids[0]
  vpc_security_group_ids      = [aws_security_group.public_web.id]
  associate_public_ip_address = true
  user_data                   = local.user_data

  tags = merge(var.tags, { Name = "${var.name}-public-web" })
}

resource "aws_instance" "private_web" {
  ami                    = data.aws_ami.al2023.id
  instance_type          = var.instance_type
  subnet_id              = local.private_subnet_ids[0]
  vpc_security_group_ids = [local.private_workload_sg_id]
  user_data              = local.user_data

  tags = merge(var.tags, { Name = "${var.name}-private-web" })
}

# ---------- ALB FRONTING THE PRIVATE INSTANCE ----------

resource "aws_lb" "web" {
  name               = "${var.name}-alb"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb.id]
  subnets            = local.public_subnet_ids

  tags = merge(var.tags, { Name = "${var.name}-alb" })
}

resource "aws_lb_target_group" "private_web" {
  name     = "${var.name}-private-web-tg"
  port     = 80
  protocol = "HTTP"
  vpc_id   = local.vpc_id

  health_check {
    path                = "/"
    healthy_threshold   = 2
    unhealthy_threshold = 2
    interval            = 15
    timeout             = 5
  }

  tags = merge(var.tags, { Name = "${var.name}-private-web-tg" })
}

resource "aws_lb_target_group_attachment" "private_web" {
  target_group_arn = aws_lb_target_group.private_web.arn
  target_id        = aws_instance.private_web.id
  port             = 80
}

resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.web.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.private_web.arn
  }
}
