output "instance_id" {
  description = "EC2 instance ID (set as EC2_INSTANCE_ID GitHub Actions variable)"
  value       = aws_instance.app.id
}

output "public_ip" {
  description = "Public IPv4 address of the EC2 instance"
  value       = aws_instance.app.public_ip
}

output "app_url" {
  description = "Application root URL"
  value       = "http://${aws_instance.app.public_ip}:${var.app_port}/"
}

output "health_url" {
  description = "Application health endpoint URL"
  value       = "http://${aws_instance.app.public_ip}:${var.app_port}/health"
}

output "cloudwatch_log_group" {
  description = "CloudWatch Log Group receiving container logs"
  value       = aws_cloudwatch_log_group.app.name
}

output "github_actions_role_arn" {
  description = "IAM Role ARN for GitHub Actions OIDC (set as AWS_ROLE_ARN GitHub secret)"
  value       = var.github_repo != "" ? aws_iam_role.github_actions_deploy[0].arn : "not-created (set github_repo variable)"
}
