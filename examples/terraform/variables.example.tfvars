# Every input a new deployer must choose, with placeholder values.
#
# This single file is a checklist. In a real repository split it as described in
# examples/terraform/repo-layout.md:
#   envs/<env>/env.tfvars         -> section 1 (shared by every stack)
#   envs/<env>/core/terraform.tfvars      -> section 2
#   envs/<env>/platform/terraform.tfvars  -> sections 3-8
#   envs/<env>/tenants.tfvars     -> section 9
# Replace every <placeholder>. Nothing here is a secret: secrets live in AWS Secrets Manager
# (see secrets-manager-prereqs.md) and are read by name.

############################################################
# 1. Environment (env.tfvars, every stack)
############################################################

aws_account_id = "<account-id>" # 12 digits; every AWS provider sets allowed_account_ids = [this]
region         = "<region>"     # primary region; us-east-1 is also used for the Cognito certificate
proj_code      = "<proj>"       # short, lower case, globally distinctive (S3 names are global)
proj_env       = "<env>"        # e.g. "dev" or "prod"; one AWS account per environment

# Written by the bootstrap stack; must match envs/<env>/backend.hcl.
state_bucket = "<proj>-<env>-tf-state-<region>"

# Existing Route53 public hosted zone you control. Terraform creates delegated child zones under it.
domain_name = "<domain>"

# Prefix for Secrets Manager names, so two environments never collide.
secrets_prefix = "<proj>/<env>/"

tags = {
  project = "<proj>"
  env     = "<env>"
  owner   = "<team-or-role>" # a role, not a person
}

############################################################
# 2. Core stack: network and cluster
############################################################

vpc_cidr = "10.0.0.0/16" # a /16; carved into private /20 x3, public /24 x3

# Principal that gets cluster-admin through an EKS access entry. Usually the IAM Identity Center
# administrator role: arn:aws:iam::<account-id>:role/aws-reserved/sso.amazonaws.com/<region-if-any>/AWSReservedSSO_<permission-set>_<suffix>
admin_role_arn = "<admin-role-arn>"

# Restrict the public API endpoint. Use your office/VPN egress CIDRs, or disable public access.
cluster_endpoint_public_access_cidrs = ["<your-egress-cidr>/32"]

eks_version = "1.34" # pick a version in standard support; upgrade one minor at a time

# EKS addon versions. Look up compatible versions with:
#   aws eks describe-addon-versions --kubernetes-version <eks_version> --addon-name <name>
eks_addon_versions = {
  coredns                   = "<coredns-version>"
  kube-proxy                = "<kube-proxy-version>"
  vpc-cni                   = "<vpc-cni-version>"
  aws-ebs-csi-driver        = "<ebs-csi-version>"
  eks-node-monitoring-agent = "<node-monitoring-version>"
}

# Interface endpoints are about USD 7-8 per AZ per month each. ECR endpoints pay off only if image
# pulls through the NAT are large. Do not add ECS (Batch-era) or RDS endpoints.
enable_ecr_interface_endpoints = false

############################################################
# 3. Platform stack: Karpenter
############################################################

karpenter_chart_version = "<karpenter-chart-version>" # matching the Karpenter IAM submodule version

# Use an alias that matches amiFamily, e.g. "al2023@latest" or "bottlerocket@latest".
# Pin a dated alias (e.g. "al2023@v20260101") in production.
karpenter_ami_family      = "AL2023"
karpenter_ami_alias       = "al2023@latest"
karpenter_root_volume_gib = 100 # make sure the block device name matches the AMI family's root device

default_nodepool_cpu_limit     = 64 # hard ceiling on total vCPU Karpenter may launch
default_nodepool_capacity      = ["spot", "on-demand"]
default_nodepool_consolidation = "WhenEmptyOrUnderutilized"

gpu_nodepool_enabled        = false
gpu_nodepool_instance_types = ["g6.2xlarge", "g5.2xlarge", "g4dn.2xlarge"]
gpu_nodepool_gpu_limit      = 4 # enforced as limits."nvidia.com/gpu"

############################################################
# 4. Platform stack: DNS, SSO, monitoring, Argo
############################################################

# The environment's own subdomain. Argo, Grafana and Cognito live under it:
#   argo.<env>.<domain>, grafana.<env>.<domain>, id.<env>.<domain>
env_subdomain_prefix = "<env>"

enable_cognito = true # false = bring your own OIDC clients via Secrets Manager (see prereqs)

argo_artifact_bucket_name = "<proj>-<env>-argo-artifacts"
loki_chunk_bucket_name    = "<proj>-<env>-loki-chunk"
loki_ruler_bucket_name    = "<proj>-<env>-loki-ruler"

# Use IRSA for Argo artifacts (useSDKCreds) instead of a static IAM user key.
argo_artifacts_use_irsa = true

############################################################
# 5. Platform stack: shared data buckets
############################################################

# Private working bucket for processing intermediates.
data_bucket_name = "<proj>-<env>-data-<region>"

# Public-read bucket that the web app's browser code reads directly (PMTiles, COG, Parquet).
public_data_bucket_name = "<data-bucket>"

# Origins allowed by CORS on the public bucket. Platform also appends every tenant origin.
public_data_bucket_cors_origins = ["https://<app-host>"]

############################################################
# 6. Platform stack: database
############################################################

rds_instance_class        = "db.t4g.medium"
rds_allocated_storage_gb  = 100
rds_storage_type          = "gp3"
rds_engine_version        = "17"
rds_backup_retention_days = 10
rds_multi_az              = false
rds_deletion_protection   = true

############################################################
# 7. Platform stack: container registries and CI identities
############################################################

# Created once per account, outside these stacks (or in bootstrap):
#   arn:aws:iam::<account-id>:oidc-provider/token.actions.githubusercontent.com
github_oidc_provider_arn = "<github-oidc-provider-arn>"

github_org = "<org>"

# One entry per image. Feeds modules/github_oidc_ecr.
ecr_repos = {
  "<proj>/csdr-cloud-spatial" = {
    # Toolkit CI pushes <git-describe> and "latest" on main, and on release events.
    # It re-pushes moving tags, so the repository must be MUTABLE.
    image_tag_mutability    = "MUTABLE"
    scan_on_push            = true
    allow_wildcard_subjects = true
    github_subjects = [
      "repo:<org>/csdr-cloud-spatial:ref:refs/heads/main",
      "repo:<org>/csdr-cloud-spatial:ref:refs/tags/v*",
    ]
  }
  "<proj>/csdr-cloud-spatial-app" = {
    # App CI pushes vX.Y.Z and sha-<commit> tags on v*.*.* tag pushes. Prefer a GitHub
    # environment with tag rules and an exact subject over the tag wildcard.
    image_tag_mutability    = "IMMUTABLE"
    scan_on_push            = true
    allow_wildcard_subjects = false
    github_subjects = [
      "repo:<org>/csdr-cloud-spatial-app:environment:ecr-publish",
    ]
  }
}

############################################################
# 8. Platform stack: Flux and notifications
############################################################

# Not used by Terraform resources, but record them here so the README and the bootstrap command
# agree. Flux is bootstrapped out of band (docs/20-deployment/aws-eks.md).
flux_repository = "<org>/<flux-repo>"
flux_branch     = "<deploy-branch>" # the ONE branch Flux reconciles; write it in the README
flux_path       = "clusters/<env>"

############################################################
# 9. Tenants (tenants.tfvars): one entry per web-app site
############################################################

# The first entry is usually your own public site. Each tenant gets: a delegated subdomain and
# certificate, an SES identity and SMTP credentials, a web-app instance (namespace, secret,
# report-PDF bucket, IRSA ServiceAccount), optional private and public buckets with CORS to its
# own origin, an optional tenant Argo ServiceAccount and optional ECR repositories.
tenants = {
  "<proj>" = {
    subdomain_prefix       = "<site-prefix>" # site at https://<site-prefix>.<domain>
    app_host               = "<app-host>"    # usually <site-prefix>.<domain>
    smtp_sender_domain     = "<site-prefix>.<domain>"
    docs_bucket_name       = "<proj>-docs-<site-prefix>"
    docs_bucket_versioning = false
    private_bucket_name    = "" # "" = none
    public_bucket_name     = "" # "" = use the shared public data bucket
    argo_service_account   = false
    ecr_repos              = {}
  }
}
