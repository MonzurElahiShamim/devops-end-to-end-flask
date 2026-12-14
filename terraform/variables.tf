variable "project_name" {
  description = "Project prefix for resource naming"
  type        = string
  default     = "devops-task"
}

variable "environment" {
  description = "Deployment environment (staging or production)"
  type        = string

  validation {
    condition     = contains(["staging", "production"], var.environment)
    error_message = "environment must be either 'staging' or 'production'."
  }
}

variable "aws_region" {
  description = "AWS region to deploy resources into"
  type        = string
  default     = "us-east-1"
}

variable "instance_type" {
  description = "EC2 instance type (Free Tier eligible: t3.micro or t2.micro)"
  type        = string
  default     = "t3.micro"
}

variable "app_port" {
  description = "Port exposed by the web application container"
  type        = number
  default     = 8080
}

variable "container_image" {
  description = "Full container image URI (e.g. ghcr.io/<owner>/<repo>:1.0.0)"
  type        = string
}

variable "app_version" {
  description = "Application semantic version passed to the container"
  type        = string
  default     = "1.0.0"
}

variable "log_level" {
  description = "Application log level"
  type        = string
  default     = "INFO"
}

variable "log_retention_days" {
  description = "CloudWatch Logs retention period in days"
  type        = number
  default     = 14
}

variable "allowed_cidr_blocks" {
  description = "CIDR blocks allowed to access the application HTTP port"
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "github_repo" {
  description = "GitHub repository in 'owner/repo' format allowed to assume the OIDC deploy role"
  type        = string
  default     = ""
}

variable "create_github_oidc_provider" {
  description = "Set to false if token.actions.githubusercontent.com OIDC provider already exists in this AWS account"
  type        = bool
  default     = true
}
