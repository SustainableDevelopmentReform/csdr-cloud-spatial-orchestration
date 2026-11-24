# Recommended infrastructure repository layout

**Purpose:** Give the directory tree, one-line purposes and backend pattern for a rebuilt private
infrastructure repository.

**Read this when:** you are creating the Terraform repository for your own AWS deployment, or
restructuring an existing one into shared platform and per-tenant states.

This layout implements the spec in
[docs/10-components/infrastructure-terraform.md](../../docs/10-components/infrastructure-terraform.md).
It differs from the reference repository in three deliberate ways: the monolithic `services` stack
is split into `platform` and per-tenant states, backends use partial configuration, and the legacy
Batch stack is gone.

## Directory tree

```text
<proj>-infrastructure/                 # private repository
├── README.md                          # stacks, apply order, prerequisites, Flux branch, contract table (keep current)
├── AGENTS.md                          # optional: rules for agents (never apply without a reviewed plan, etc.)
├── .terraform-version                 # pinned Terraform version (tfenv) or use .tool-versions
├── .pre-commit-config.yaml            # terraform_fmt, terraform_validate, terraform_tflint, yamllint, whitespace
├── .tflint.hcl                        # tflint with the aws ruleset
├── .github/
│   └── workflows/
│       ├── pr.yaml                    # fmt, tflint, validate, offline `terraform test` per module
│       └── plan-apply.yaml            # OIDC role: plan on PR, apply on the protected branch, one job per stack
├── modules/
│   ├── bootstrap/                     # state bucket, log bucket, optional DynamoDB lock table
│   ├── vpc/                           # VPC, subnets, NAT, gateway endpoints (S3, DynamoDB), optional ECR endpoints
│   ├── eks_core/                      # EKS cluster, Fargate system profiles, addons, Karpenter IAM + SQS
│   ├── karpenter/                     # Karpenter Helm chart, EC2NodeClass, default + GPU NodePools
│   ├── external_dns/                  # external-dns Helm chart + IRSA scoped to the given zone IDs
│   ├── flux_prereqs/                  # flux-system namespace, slack-webhook secret
│   ├── subdomain/                     # delegated child zone, NS record, ACM cert (us-east-1 for Cognito)
│   ├── auth/                          # Cognito user pool + custom domain for Argo and Grafana SSO
│   ├── monitoring/                    # monitoring namespace, grafana-config, Loki buckets + IRSA SA
│   ├── argo/                          # argo namespace, argo-values, SSO client, artifact bucket, workflow SA, csdr-api
│   ├── service_account/               # IRSA-to-S3 primitive (see ./modules/service_account)
│   ├── rds/                           # PostgreSQL, credentials in Secrets Manager, db/db-endpoint ExternalName
│   ├── web_app/                       # one app instance: namespace, secret, docs bucket, IRSA SA
│   ├── email/                         # SES identity, DKIM, SMTP credentials
│   ├── s3/                            # bucket with optional versioning, public read, CORS
│   ├── github_oidc_ecr/               # ECR repo + GitHub OIDC publish role (see ./modules/github_oidc_ecr)
│   ├── github_oidc_role/              # generic GitHub OIDC role: exact subjects + a policy document
│   └── tenant/                        # one tenant: web_app + email + buckets + tenant Argo SA + ECR + CI roles
│       └── tests/                     # plan-only `terraform test` files with mocked providers
└── envs/
    └── <env>/                         # one directory per environment; one AWS account per environment
        ├── backend.hcl                # partial backend settings shared by every stack in this env
        ├── env.tfvars                 # account ID, region, proj_code, proj_env, state bucket, domain
        ├── tenants.tfvars             # the tenants map, read by platform and by each tenant stack
        ├── bootstrap/                 # local state; creates the state bucket named in backend.hcl
        │   ├── main.tf
        │   ├── variables.tf
        │   └── outputs.tf
        ├── core/                      # state key core/terraform.tfstate
        │   ├── main.tf                # module "vpc", module "eks_core"
        │   ├── providers.tf           # backend "s3" {} + aws provider with allowed_account_ids
        │   ├── variables.tf
        │   ├── outputs.tf             # VPC, subnets, cluster, OIDC, Karpenter IDs
        │   └── terraform.tfvars       # vpc_cidr, admin role, EKS + addon versions
        ├── platform/                  # state key platform/terraform.tfstate; reads core
        │   ├── main.tf                # karpenter, external_dns, flux_prereqs, subdomains, auth, monitoring,
        │   │                          # argo, rds, shared buckets, ECR repos for toolkit and app
        │   ├── remote_state.tf        # data "terraform_remote_state" "core"
        │   ├── providers.tf           # aws, aws.us_east_1, kubernetes, helm, kubectl
        │   ├── variables.tf
        │   ├── outputs.tf             # zone IDs, cert ARNs, bucket names, Cognito pool, argo namespace
        │   └── terraform.tfvars       # RDS class, node AMI, NodePool limits, ECR repos
        └── tenants/
            └── <tenant>/              # state key tenants/<tenant>/terraform.tfstate; reads core + platform
                ├── main.tf            # module "tenant" { ... }
                ├── remote_state.tf
                ├── providers.tf
                └── variables.tf
```

Ownership rule for tenants: the `platform` stack reads `tenants.tfvars` and owns everything that is
a **shared list** (tenant hosted zones and certificates, external-dns domain filters, CORS origins
on the shared public bucket, shared Argo grants). Each `tenants/<tenant>` stack owns everything
that belongs to one tenant only (web-app instance, SES identity, tenant buckets, tenant Argo
ServiceAccount, ECR repositories, CI roles) and reads zone IDs from `platform` outputs. Nobody
hand-edits a shared list. If you only ever have one site, you may skip `tenants/` and call
`module "web_app"` and `module "email"` from `platform`.

For a private derived deployment, keep `envs/` (tfvars, tenant config, runbooks) in a private
overlay repository and reference the modules by git ref:

```hcl
module "tenant" {
  source = "git::https://github.com/<org>/<modules-repo>.git//modules/tenant?ref=v1.2.0"
  # ...
}
```

## Partial backend configuration

Do not write the state bucket name into any `.tf` file. Each stack declares an empty backend:

```hcl
# envs/<env>/core/providers.tf
terraform {
  required_version = ">= 1.10.0"

  backend "s3" {}

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

provider "aws" {
  region              = var.region
  allowed_account_ids = [var.aws_account_id]
}
```

The environment supplies the shared settings once:

```hcl
# envs/<env>/backend.hcl
bucket       = "<proj>-<env>-tf-state-<region>"
region       = "<region>"
encrypt      = true
use_lockfile = true # S3-native locking, Terraform >= 1.10. Older: dynamodb_table = "<proj>-<env>-tf-lock"
```

Each stack adds only its key at init time:

```bash
cd envs/<env>/core
terraform init -backend-config=../backend.hcl -backend-config="key=core/terraform.tfstate"
terraform plan -var-file=../env.tfvars -out=core.tfplan
terraform apply core.tfplan
```

```bash
cd envs/<env>/platform
terraform init -backend-config=../backend.hcl -backend-config="key=platform/terraform.tfstate"
terraform plan -var-file=../env.tfvars -var-file=../tenants.tfvars -out=platform.tfplan
```

Remote-state reads take the bucket from a variable, never a literal:

```hcl
# envs/<env>/platform/remote_state.tf
data "terraform_remote_state" "core" {
  backend = "s3"
  config = {
    bucket = var.state_bucket
    key    = "core/terraform.tfstate"
    region = var.region
  }
}

locals {
  core = data.terraform_remote_state.core.outputs
}
```

Values shared by every stack (`aws_account_id`, `region`, `proj_code`, `proj_env`,
`state_bucket`, `domain_name`) live in `envs/<env>/env.tfvars` and are passed with `-var-file`,
because Terraform only auto-loads `*.auto.tfvars` from the stack's own directory. A stack declares
only the variables it uses; values in a var file that a stack does not declare produce a warning,
not an error.

## Related

- [README.md](README.md): index of the Terraform examples
- [variables.example.tfvars](variables.example.tfvars): every deployer input with placeholders
- [secrets-manager-prereqs.md](secrets-manager-prereqs.md): secrets to create before the first apply
- [docs/10-components/infrastructure-terraform.md](../../docs/10-components/infrastructure-terraform.md): the module spec
- [docs/20-deployment/aws-eks.md](../../docs/20-deployment/aws-eks.md): the build procedure
