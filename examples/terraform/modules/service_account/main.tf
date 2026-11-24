# IRSA-to-S3 primitive.
#
# Creates:
#   1. an IAM policy granting list/read on read+write buckets, put/delete on write buckets
#      (optionally under one prefix), and optional object-version reads;
#   2. an IAM role assumable only by system:serviceaccount:<namespace>:<name> through the cluster's
#      OIDC provider (IRSA);
#   3. optionally, the Kubernetes ServiceAccount annotated with that role, and a RoleBinding to an
#      existing namespaced Role (for example the Argo chart's "argo-workflows-workflow" Role).
#
# Used by the argo workflow ServiceAccount, Loki, and every web-app instance.
# The kubernetes provider must be configured by the calling stack.

terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.0"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = ">= 2.20"
    }
  }
}

data "aws_partition" "current" {}

locals {
  s3_arn_prefix = "arn:${data.aws_partition.current.partition}:s3:::"

  name_prefix = "${var.proj_code}-${var.proj_env}"
  role_name   = coalesce(var.role_name, "svc-${local.name_prefix}-${var.name}")
  policy_name = "${local.role_name}-s3"

  all_buckets = distinct(concat(var.read_bucket_names, var.write_bucket_names))

  bucket_arns = [for b in local.all_buckets : "${local.s3_arn_prefix}${b}"]
  object_arns = [for b in local.all_buckets : "${local.s3_arn_prefix}${b}/*"]

  write_object_arns = [
    for b in var.write_bucket_names : "${local.s3_arn_prefix}${b}/${var.write_path}*"
  ]

  version_bucket_arns = [for b in var.version_read_bucket_names : "${local.s3_arn_prefix}${b}"]
  version_object_arns = [for b in var.version_read_bucket_names : "${local.s3_arn_prefix}${b}/*"]
}

data "aws_iam_policy_document" "s3" {
  statement {
    sid       = "ListBuckets"
    effect    = "Allow"
    actions   = ["s3:ListBucket", "s3:GetBucketLocation"]
    resources = local.bucket_arns
  }

  statement {
    sid       = "ReadObjects"
    effect    = "Allow"
    actions   = ["s3:GetObject", "s3:GetObjectTagging"]
    resources = local.object_arns
  }

  dynamic "statement" {
    for_each = length(var.write_bucket_names) > 0 ? [1] : []

    content {
      sid    = "WriteObjects"
      effect = "Allow"
      actions = [
        "s3:PutObject",
        "s3:PutObjectTagging",
        "s3:DeleteObject",
        "s3:AbortMultipartUpload",
        "s3:ListMultipartUploadParts",
      ]
      resources = local.write_object_arns
    }
  }

  dynamic "statement" {
    for_each = length(var.version_read_bucket_names) > 0 ? [1] : []

    content {
      sid       = "ReadObjectVersions"
      effect    = "Allow"
      actions   = ["s3:ListBucketVersions", "s3:GetObjectVersion", "s3:GetObjectVersionTagging"]
      resources = concat(local.version_bucket_arns, local.version_object_arns)
    }
  }
}

resource "aws_iam_policy" "s3" {
  name        = local.policy_name
  description = "S3 access for ServiceAccount ${var.namespace}/${var.name}"
  policy      = data.aws_iam_policy_document.s3.json
  tags        = var.tags

  lifecycle {
    precondition {
      condition     = length(local.all_buckets) > 0
      error_message = "Set at least one of read_bucket_names or write_bucket_names."
    }
  }
}

# IRSA role. Pinned to the 5.x line of terraform-aws-modules/iam, where the submodule is
# "iam-role-for-service-accounts-eks". Version 6.x renamed it to "iam-role-for-service-accounts"
# and changed its inputs; port deliberately if you upgrade.
module "irsa" {
  source  = "terraform-aws-modules/iam/aws//modules/iam-role-for-service-accounts-eks"
  version = "~> 5.60"

  role_name            = local.role_name
  max_session_duration = var.max_session_duration

  oidc_providers = {
    main = {
      provider_arn               = var.oidc_provider_arn
      namespace_service_accounts = ["${var.namespace}:${var.name}"]
    }
  }

  role_policy_arns = {
    s3 = aws_iam_policy.s3.arn
  }

  tags = var.tags
}

resource "kubernetes_service_account_v1" "this" {
  count = var.create_service_account ? 1 : 0

  metadata {
    name      = var.name
    namespace = var.namespace
    labels    = var.service_account_labels

    annotations = {
      "eks.amazonaws.com/role-arn" = module.irsa.iam_role_arn
    }
  }

  automount_service_account_token = true
}

# Optional binding to a Role that already exists (or will be created later, e.g. by a Flux
# HelmRelease). A RoleBinding to a Role that does not exist yet is accepted by Kubernetes and
# takes effect when the Role appears.
resource "kubernetes_role_binding_v1" "this" {
  count = var.create_service_account && var.role_binding_role_name != null ? 1 : 0

  metadata {
    name      = "${var.name}-${var.role_binding_role_name}"
    namespace = var.namespace
  }

  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "Role"
    name      = var.role_binding_role_name
  }

  subject {
    kind      = "ServiceAccount"
    name      = var.name
    namespace = var.namespace
  }

  depends_on = [kubernetes_service_account_v1.this]
}
