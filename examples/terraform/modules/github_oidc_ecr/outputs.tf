output "repository_name" {
  description = "ECR repository name. Use as the AWS_ECR_REPO variable in the publishing repository's CI."
  value       = aws_ecr_repository.this.name
}

output "repository_arn" {
  description = "ECR repository ARN."
  value       = aws_ecr_repository.this.arn
}

output "repository_url" {
  description = "Repository URL, <account-id>.dkr.ecr.<region>.amazonaws.com/<repository_name>."
  value       = aws_ecr_repository.this.repository_url
}

output "publish_role_arn" {
  description = "Role ARN for aws-actions/configure-aws-credentials (role-to-assume) in the publishing workflow."
  value       = aws_iam_role.publish.arn
}

output "publish_role_name" {
  description = "Role name."
  value       = aws_iam_role.publish.name
}
