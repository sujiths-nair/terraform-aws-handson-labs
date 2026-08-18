output "public_instance_ip" {
  value = aws_instance.public_web.public_ip
}

output "public_instance_url" {
  value = "http://${aws_instance.public_web.public_ip}"
}

output "private_instance_ip" {
  value = aws_instance.private_web.private_ip
}

output "alb_dns_name" {
  value = aws_lb.web.dns_name
}

output "alb_url" {
  value = "http://${aws_lb.web.dns_name}"
}
