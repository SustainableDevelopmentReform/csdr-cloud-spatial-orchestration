variable "repository_name" {
  description = "Full ECR repository name, e.g. \"<proj>/csdr-cloud-spatial\". Lower case, digits, '-', '_', '.', '/'."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9]+(?:[._-][a-z0-9]+)*(?:/[a-z0-9]+(?:[._-][a-z0-9]+)*)*$", var.repository_name))
    error_message = "repository_name must be a valid ECR repository name (lower case, may contain '/')."
  }
}

variable "image_tag_mutability" {
  description = <<-EOT
    MUTABLE or IMMUTABLE. Prefer IMMUTABLE and deploy by digest or unique tag. The toolkit's CI
    re-pushes moving tags ("latest" and a registry build cache tag), so its repository must be
    MUTABLE unless you change that CI. The app's CI pushes unique vX.Y.Z and sha-<commit> tags and
    works with IMMUTABLE.
  EOT
  type        = string
  default     = "IMMUTABLE"

  validation {
    condition     = contains(["MUTABLE", "IMMUTABLE"], var.image_tag_mutability)
    error_message = "image_tag_mutability must be MUTABLE or IMMUTABLE."
  }
}

variable "scan_on_push" {
  description = "Run ECR basic scanning when an image is pushed."
  type        = bool
  default     = true
}

variable "force_delete" {
  description = "Allow terraform destroy to delete the repository while it still contains images."
  type        = bool
  default     = false
}

variable "untagged_image_expiry_days" {
  description = "Expire untagged images after this many days. 0 disables the lifecycle policy."
  type        = number
  default     = 14
}

variable "github_oidc_provider_arn" {
  description = "ARN of the account's IAM OIDC provider for token.actions.githubusercontent.com."
  type        = string
}

variable "github_subjects" {
  description = "Exact GitHub OIDC token subjects allowed to assume the publish role. See the header of main.tf."
  type        = list(string)

  validation {
    condition     = length(var.github_subjects) > 0
    error_message = "Provide at least one GitHub OIDC subject."
  }
}

variable "allow_wildcard_subjects" {
  description = "Permit '*' in github_subjects (switches the condition to StringLike). Off by default."
  type        = bool
  default     = false
}

variable "role_name" {
  description = "Override for the IAM role name. Default: ecr-<repository_name with '/' replaced by '-'>-publish."
  type        = string
  default     = null
}

variable "max_session_duration" {
  description = "Maximum role session length in seconds."
  type        = number
  default     = 3600
}

variable "tags" {
  description = "Tags for the repository and role."
  type        = map(string)
  default     = {}
}
