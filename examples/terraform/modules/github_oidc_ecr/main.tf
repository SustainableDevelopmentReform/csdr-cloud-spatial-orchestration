# ECR repository plus a GitHub Actions OIDC role that can push and pull that repository only.
#
# Trust is limited to the GitHub OIDC audience "sts.amazonaws.com" and to an explicit list of
# token subjects. Subjects look like:
#
#   repo:<org>/<repo>:ref:refs/heads/<branch>     a push to (or workflow_dispatch on) one branch
#   repo:<org>/<repo>:ref:refs/tags/<tag>         a tag push or a release event for one tag
#   repo:<org>/<repo>:environment:<environment>   any job that declares `environment: <environment>`
#   repo:<org>/<repo>:pull_request                any pull request (do not grant push to this)
#
# Prefer exact subjects. Tag-triggered publishing (e.g. the app's vX.Y.Z tags) either needs a
# wildcard such as "repo:<org>/<repo>:ref:refs/tags/v*" (set allow_wildcard_subjects = true) or,
# better, a GitHub environment with tag protection rules and the exact environment subject.
#
# Immutable-ID subjects: the default subject names the repository by "<org>/<repo>", so a renamed
# or re-created repository with the same name would match. GitHub lets an organisation or
# repository customise the subject claim through its REST API ("OIDC subject claim
# customization", include_claim_keys). With include_claim_keys = ["repository_owner_id",
# "repository_id", "ref"] the subject becomes, for example:
#
#   repository_owner_id:<org-numeric-id>:repository_id:<repo-numeric-id>:ref:refs/heads/<branch>
#
# which survives renames and cannot be claimed by a new repository. If you enable it, put that
# exact string in github_subjects. Check the current GitHub documentation for the exact format
# produced by the claim keys you choose.
#
# The GitHub OIDC provider (token.actions.githubusercontent.com) is account-wide and is created
# once, outside this module; pass its ARN in.

terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.0"
    }
  }
}

locals {
  role_name = coalesce(var.role_name, "ecr-${replace(var.repository_name, "/", "-")}-publish")

  subjects_have_wildcard = anytrue([for s in var.github_subjects : strcontains(s, "*")])
  subject_condition_test = local.subjects_have_wildcard ? "StringLike" : "StringEquals"
}

resource "aws_ecr_repository" "this" {
  name                 = var.repository_name
  image_tag_mutability = var.image_tag_mutability
  force_delete         = var.force_delete

  image_scanning_configuration {
    scan_on_push = var.scan_on_push
  }

  encryption_configuration {
    encryption_type = "AES256"
  }

  tags = var.tags
}

resource "aws_ecr_lifecycle_policy" "this" {
  count = var.untagged_image_expiry_days > 0 ? 1 : 0

  repository = aws_ecr_repository.this.name

  policy = jsonencode({
    rules = [
      {
        rulePriority = 1
        description  = "Expire untagged images after ${var.untagged_image_expiry_days} days"
        selection = {
          tagStatus   = "untagged"
          countType   = "sinceImagePushed"
          countUnit   = "days"
          countNumber = var.untagged_image_expiry_days
        }
        action = {
          type = "expire"
        }
      }
    ]
  })
}

data "aws_iam_policy_document" "trust" {
  statement {
    sid     = "GitHubActionsOIDC"
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [var.github_oidc_provider_arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = local.subject_condition_test
      variable = "token.actions.githubusercontent.com:sub"
      values   = var.github_subjects
    }
  }
}

resource "aws_iam_role" "publish" {
  name                 = local.role_name
  description          = "GitHub Actions push/pull for ECR repository ${var.repository_name}"
  assume_role_policy   = data.aws_iam_policy_document.trust.json
  max_session_duration = var.max_session_duration
  tags                 = var.tags

  lifecycle {
    precondition {
      condition     = var.allow_wildcard_subjects || !local.subjects_have_wildcard
      error_message = "github_subjects contains a wildcard. Use exact subjects, or set allow_wildcard_subjects = true deliberately."
    }

    precondition {
      condition     = alltrue([for s in var.github_subjects : !endswith(s, ":*") && s != "*"])
      error_message = "A subject ending in \":*\" trusts every branch, tag and pull request of the repository. Name the refs or environments explicitly."
    }
  }
}

data "aws_iam_policy_document" "publish" {
  statement {
    sid       = "EcrLogin"
    effect    = "Allow"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }

  statement {
    sid    = "PushPullThisRepository"
    effect = "Allow"
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:BatchGetImage",
      "ecr:GetDownloadUrlForLayer",
      "ecr:InitiateLayerUpload",
      "ecr:UploadLayerPart",
      "ecr:CompleteLayerUpload",
      "ecr:PutImage",
      "ecr:DescribeImages",
      "ecr:DescribeRepositories",
      "ecr:ListImages",
    ]
    resources = [aws_ecr_repository.this.arn]
  }
}

resource "aws_iam_role_policy" "publish" {
  name   = "ecr-push-pull"
  role   = aws_iam_role.publish.id
  policy = data.aws_iam_policy_document.publish.json
}
