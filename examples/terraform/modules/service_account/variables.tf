variable "proj_code" {
  description = "Short project code used in resource names, e.g. \"acme\"."
  type        = string
}

variable "proj_env" {
  description = "Environment name used in resource names, e.g. \"dev\"."
  type        = string
}

variable "name" {
  description = "Kubernetes ServiceAccount name. Also used in the IAM role name. Kebab-case."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9]([-a-z0-9]*[a-z0-9])?$", var.name))
    error_message = "name must be lower-case kebab-case (a valid Kubernetes name)."
  }
}

variable "namespace" {
  description = "Kubernetes namespace of the ServiceAccount. The namespace must already exist."
  type        = string
}

variable "oidc_provider_arn" {
  description = "ARN of the EKS cluster's IAM OIDC provider (output of the core stack)."
  type        = string
}

variable "read_bucket_names" {
  description = "Buckets the role may list and read."
  type        = list(string)
  default     = []
}

variable "write_bucket_names" {
  description = "Buckets the role may list, read, write and delete in. Write is limited to write_path."
  type        = list(string)
  default     = []
}

variable "write_path" {
  description = "Optional key prefix that writes are limited to, e.g. \"reports/\". Empty means the whole bucket."
  type        = string
  default     = ""

  validation {
    condition     = var.write_path == "" || (endswith(var.write_path, "/") && !startswith(var.write_path, "/"))
    error_message = "write_path must be empty or a relative prefix ending in \"/\", e.g. \"reports/\"."
  }
}

variable "version_read_bucket_names" {
  description = "Buckets whose object versions the role may list and read. Never grants version deletion."
  type        = list(string)
  default     = []
}

variable "create_service_account" {
  description = "Create the Kubernetes ServiceAccount. Set false when a Helm chart creates it and you only need the role ARN."
  type        = bool
  default     = true
}

variable "role_binding_role_name" {
  description = "Optional namespaced Role to bind the ServiceAccount to, e.g. \"argo-workflows-workflow\" in the argo namespace."
  type        = string
  default     = null
}

variable "role_name" {
  description = "Override for the IAM role name (max 64 characters). Default: svc-<proj_code>-<proj_env>-<name>."
  type        = string
  default     = null
}

variable "max_session_duration" {
  description = "Maximum role session length in seconds (3600-43200). Long workflows need more than the 1 h default."
  type        = number
  default     = 10800
}

variable "service_account_labels" {
  description = "Labels to add to the ServiceAccount."
  type        = map(string)
  default     = {}
}

variable "tags" {
  description = "Tags for the IAM role and policy."
  type        = map(string)
  default     = {}
}
