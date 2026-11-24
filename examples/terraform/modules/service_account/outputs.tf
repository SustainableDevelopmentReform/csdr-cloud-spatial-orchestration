output "iam_role_arn" {
  description = "ARN of the IRSA role. Annotate a ServiceAccount with it when create_service_account = false."
  value       = module.irsa.iam_role_arn
}

output "iam_role_name" {
  description = "Name of the IRSA role."
  value       = module.irsa.iam_role_name
}

output "iam_policy_arn" {
  description = "ARN of the S3 access policy attached to the role."
  value       = aws_iam_policy.s3.arn
}

output "service_account_name" {
  description = "ServiceAccount name (whether or not this module created it)."
  value       = var.name
}

output "namespace" {
  description = "Namespace of the ServiceAccount."
  value       = var.namespace
}
