output "vpc_id" {
  description = "VPC ID"
  value       = aws_vpc.main.id
}

output "public_subnet_ids" {
  description = "Public subnet IDs"
  value       = [aws_subnet.public_a.id, aws_subnet.public_b.id]
}

output "private_subnet_ids" {
  description = "Private subnet IDs"
  value       = [aws_subnet.private_a.id, aws_subnet.private_b.id]
}

output "alb_sg_id" {
  description = "ALB security group ID"
  value       = aws_security_group.alb.id
}

output "app_sg_id" {
  description = "App security group ID"
  value       = aws_security_group.app.id
}

output "db_sg_id" {
  description = "Database security group ID"
  value       = aws_security_group.db.id
}

output "db_endpoint" {
  description = "RDS PostgreSQL endpoint"
  value       = aws_db_instance.main.endpoint
}

output "db_name" {
  description = "Database name"
  value       = aws_db_instance.main.db_name
}

output "alb_dns_name" {
  description = "ALB DNS name — paste this in your browser to reach the app"
  value       = aws_lb.main.dns_name
}

output "s3_bucket_name" {
  description = "S3 bucket — upload your app.zip here"
  value       = aws_s3_bucket.artifacts.bucket
}


output "codedeploy_app_name" {
  description = "CodeDeploy application name"
  value       = aws_codedeploy_app.main.name
}

output "codedeploy_deployment_group" {
  description = "CodeDeploy deployment group name"
  value       = aws_codedeploy_deployment_group.main.deployment_group_name
}

output "bastion_public_ip" {
  description = "Bastion host public IP — SSH into this first"
  value       = aws_instance.bastion.public_ip
}

output "ssh_to_bastion" {
  description = "SSH command to connect to the bastion"
  value       = "ssh -i ${var.project_name}-key.pem ec2-user@${aws_instance.bastion.public_ip}"
}