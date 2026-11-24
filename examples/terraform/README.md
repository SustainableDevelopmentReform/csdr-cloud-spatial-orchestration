# Terraform examples

**Purpose:** Index of the generic Terraform material for rebuilding the framework's private
infrastructure repository on AWS.

**Read this when:** you are creating your own infrastructure repository, or you want the two
reusable modules (IRSA-to-S3 and ECR with a GitHub OIDC publish role).

These files are generic and safe to copy. They are not a complete repository. The full module
spec is [docs/10-components/infrastructure-terraform.md](../../docs/10-components/infrastructure-terraform.md)
and the build procedure is [docs/20-deployment/aws-eks.md](../../docs/20-deployment/aws-eks.md).

## Files

| Path | What it is |
|---|---|
| [repo-layout.md](repo-layout.md) | Recommended directory tree, ownership rules for platform versus tenant stacks, and the partial `-backend-config` pattern |
| [variables.example.tfvars](variables.example.tfvars) | Every input a deployer must choose, with placeholders and comments, grouped by stack |
| [secrets-manager-prereqs.md](secrets-manager-prereqs.md) | Secrets Manager secrets to create before the first apply: names, value shapes, commands |
| [modules/service_account/](modules/service_account/) | IRSA-to-S3 primitive: S3 policy for read and write bucket lists (optional write prefix and version reads), IRSA role, optional annotated ServiceAccount and RoleBinding |
| [modules/github_oidc_ecr/](modules/github_oidc_ecr/) | ECR repository with scanning and an untagged-image lifecycle rule, plus a GitHub Actions OIDC role that can push and pull that repository only, trusting exact subjects |

The modules are written for this guide from the reference repository's behaviour, with the
weaknesses listed in the spec fixed. They parse as HCL but have not been applied to a live account
(checked 2026-11). Run `terraform init -backend=false && terraform validate` in each module
directory before use.

## Using `service_account`

```hcl
module "argo_workflow_sa" {
  source = "../../modules/service_account"

  proj_code         = var.proj_code
  proj_env          = var.proj_env
  name              = "argo-workflow-sa"
  namespace         = "argo"
  oidc_provider_arn = local.core.oidc_provider_arn

  read_bucket_names  = [var.public_data_bucket_name]
  write_bucket_names = [var.data_bucket_name, var.public_data_bucket_name]

  # The Role is created later by the argo-workflows Helm release (Flux). Binding early is fine.
  role_binding_role_name = "argo-workflows-workflow"

  tags = var.tags
}

module "web_app_sa" {
  source = "../../modules/service_account"

  proj_code          = var.proj_code
  proj_env           = var.proj_env
  name               = "${var.proj_code}-${var.instance}-web-app-sa"
  namespace          = kubernetes_namespace_v1.web_app.metadata[0].name
  oidc_provider_arn  = local.core.oidc_provider_arn
  write_bucket_names = [module.docs_bucket.name]
  write_path         = "reports/" # the app stores report PDFs under reports/<id>/published.pdf
}
```

The calling stack must configure the `aws` and `kubernetes` providers. When a Helm chart creates
the ServiceAccount itself (for example Loki), set `create_service_account = false` and pass
`module.<name>.iam_role_arn` into the chart values instead.

## Using `github_oidc_ecr`

```hcl
module "ecr" {
  source   = "../../modules/github_oidc_ecr"
  for_each = var.ecr_repos

  repository_name          = each.key
  image_tag_mutability     = each.value.image_tag_mutability
  scan_on_push             = each.value.scan_on_push
  github_subjects          = each.value.github_subjects
  allow_wildcard_subjects  = each.value.allow_wildcard_subjects
  github_oidc_provider_arn = var.github_oidc_provider_arn
  tags                     = var.tags
}

output "ecr_repositories" {
  value = {
    for k, m in module.ecr : k => {
      url              = m.repository_url
      publish_role_arn = m.publish_role_arn
    }
  }
}
```

Copy `publish_role_arn` into the publishing repository's workflow (`role-to-assume`) and set the
repository variable `AWS_ECR_REPO` to the repository name. See
[docs/20-deployment/aws-eks.md](../../docs/20-deployment/aws-eks.md#10-publish-the-toolkit-and-app-images).

## Related

- [docs/10-components/infrastructure-terraform.md](../../docs/10-components/infrastructure-terraform.md): module spec and Terraform-to-Flux contract
- [docs/20-deployment/aws-eks.md](../../docs/20-deployment/aws-eks.md): step-by-step build
- [docs/20-deployment/secrets-and-identity.md](../../docs/20-deployment/secrets-and-identity.md): identities and secrets across components
- [examples/flux/](../flux/): the Flux side of the contract
