# Infrastructure repository (Terraform) specification

**Purpose:** Specify the private Terraform repository that builds the AWS account, network, EKS
cluster and every cloud resource the framework needs, in enough detail to rebuild an equivalent
repository for your own AWS account.

**Read this when:** you are creating or reviewing your own infrastructure repository, you need to
know what Terraform must create before Flux can install the cluster software, or you are changing
the shared infrastructure.

The step-by-step build is in [../20-deployment/aws-eks.md](../20-deployment/aws-eks.md). This page
is the spec it follows. Facts were checked in 2026-11 against the private infrastructure repository
and a read-only inventory of the reference deployment. Statements marked *inferred* were not tested.

---

## 1. Purpose and why the repository is private

The infrastructure repository (`csdr-cloud-spatial-terraform` in the reference deployment) holds
Terraform root stacks and modules for one AWS account. It creates:

- the network and the EKS cluster;
- the AWS-side identities (IAM roles for service accounts, GitHub Actions OIDC roles);
- the storage (S3 buckets, RDS PostgreSQL, ECR repositories);
- DNS, certificates, Cognito single sign-on and SES email;
- a small set of Kubernetes namespaces, Secrets and ServiceAccounts that the Flux repository
  expects to find (the [Terraform-to-Flux contract](#5-the-terraform-to-flux-contract)).

It is private because its variable files and module defaults name the account, domains, buckets,
GitHub organisation and any tenant projects deployed into the account. The modules themselves are
generic. A rebuild should keep the generic modules in a shareable repository and the
environment-specific values in a private one (see [section 10](#10-tenant-overlays-and-the-recommended-multi-tenant-design)).

Terraform does **not** install Flux, Argo Workflows, Argo Events, cert-manager, ingress-nginx,
the monitoring stack or the web app. Those are installed by Flux, see
[cluster-flux-argo.md](cluster-flux-argo.md). The two in-cluster components Terraform does install
are Karpenter (and its NodePools) and external-dns.

## 2. Stack layering

The repository has independent root stacks, each with its own state file. Later stacks read
earlier stacks' outputs through `terraform_remote_state`.

```mermaid
flowchart TD
  subgraph S0["0 bootstrap (local state)"]
    B1[S3 state bucket + access-log bucket]
    B2[DynamoDB lock table]
  end
  subgraph S1["1 core (state key core/)"]
    C1[VPC: 3 AZ, private/public/db subnets, single NAT, VPC endpoints]
    C2[EKS control plane, no managed node groups]
    C3[Fargate profiles: kube-system, karpenter, flux-system, external-dns]
    C4[Addons: CoreDNS on Fargate, kube-proxy, vpc-cni, EBS CSI, node monitoring]
    C5[Karpenter AWS side: controller IRSA role, node role, SQS interruption queue]
  end
  subgraph S2["2 services (state key services/)"]
    D1[S3 data buckets]
    D2[ECR repos + GitHub OIDC publish roles]
    D3[Karpenter Helm chart, EC2NodeClass, NodePools]
    D4[external-dns]
    D5[flux-system namespace + slack-webhook secret]
    D6[Delegated subdomains + ACM certs]
    D7[Cognito user pool for Argo and Grafana SSO]
    D8[Monitoring prerequisites: grafana-config, Loki buckets + IRSA]
    D9[Argo prerequisites: argo-values, SSO client, artifact bucket, workflow SA, csdr-api]
    D10[RDS PostgreSQL + db-endpoint ExternalName]
    D11[Web-app instances: namespace, secret, docs bucket, IRSA SA]
    D12[SES identities + SMTP credentials]
  end
  subgraph S3["3 workflows (optional, legacy)"]
    E1[AWS Batch compute envs, queues, job definition]
  end
  S0 -->|state bucket + lock table| S1
  S1 -->|remote state: VPC, subnets, cluster, OIDC, Karpenter IDs| S2
  S1 -->|remote state| S3
  S2 -->|remote state: data bucket| S3
  S2 -->|pre-seeded Secrets and ServiceAccounts| F[Flux repository, installed out of band]
```

| Order | Stack | State | Creates | Reads |
|---|---|---|---|---|
| 0 | `bootstrap` | local | Versioned S3 state bucket, access-log bucket, DynamoDB lock table | nothing |
| 1 | `core` | `core/terraform.tfstate` | VPC, subnets, NAT, VPC endpoints, EKS cluster, Fargate profiles, addons, Karpenter IAM and SQS queue, EBS CSI IRSA role, CoreDNS autoscaler | nothing |
| 2 | `services` | `services/terraform.tfstate` | Everything listed in the `services` box above | `core` |
| 3 | `workflows` | `workflows/terraform.tfstate` | AWS Batch (legacy, unused) | `core`, `services` |

The reference deployment has a single environment directory. Its public "production" site is a
second web-app instance inside the same account, cluster and `services` state, not a separate
environment. Use a dedicated account per environment in a rebuild.

### 2.1 How outputs flow

| Producer | Output | Consumer |
|---|---|---|
| `core` | VPC ID, VPC CIDR, private subnet IDs, VPC-endpoint security group ID | `services` (RDS, security groups) |
| `core` | Cluster name, endpoint, CA data | `services` providers (`kubernetes`, `helm`, `kubectl`) authenticated with an `aws_eks_cluster_auth` token |
| `core` | Cluster OIDC provider and its ARN | every IRSA role in `services` |
| `core` | Karpenter interruption queue name, controller role ARN, node role name | Karpenter Helm values and `EC2NodeClass` in `services` |
| `services` | Data bucket name | `workflows` (Batch job policy) |
| `services` | GitHub OIDC role ARNs per ECR repository | CI configuration of the toolkit and app repositories (copied by hand) |

### 2.2 Apply and destroy order

Apply in the order bootstrap, core, services, workflows. Destroy in reverse.

**Two-pass caveat.** A first `services` apply on a fresh cluster does not converge in one pass:

1. The `kubernetes`, `helm` and `kubectl` providers need the EKS API to exist, so `core` must be
   fully applied first.
2. The Karpenter `EC2NodeClass` and `NodePool` objects are custom resources. Their CRDs arrive with
   the Karpenter Helm chart, so the manifests fail to plan or apply until the chart is installed.
   Apply `-target` the Karpenter Helm release first, then run a full apply.
3. The Cognito custom domain needs the ACM certificate validated and an A record at the parent of
   the custom domain. These resolve within one apply, but a slow DNS validation can time out;
   rerun the apply.

Destroy has its own traps: Kubernetes-created load balancers and EBS volumes are not in Terraform
state and block VPC deletion; RDS has deletion protection; the S3 module sets `prevent_destroy`.
The full teardown order is in [../20-deployment/aws-eks.md](../20-deployment/aws-eks.md#18-teardown).

## 3. Module-by-module specification

Versions are those pinned in the reference repository (checked 2026-11). Use current versions in a
rebuild, but keep the same shape.

| Module | AWS / Kubernetes resources | Key variables | Purpose | Notes |
|---|---|---|---|---|
| `bootstrap` | Wraps `trussworks/bootstrap/aws` 7.0.0: versioned state bucket, log bucket, DynamoDB lock table | `account_alias` (`<proj>-<env>-env`), `dynamodb_table_name`, `region`, `manage_account_alias = false` | Remote state backend | Destroy needs every object version purged first. On Terraform >= 1.10 the S3 backend can lock with `use_lockfile = true`, which removes the need for DynamoDB. |
| `vpc` | `terraform-aws-modules/vpc` 6.x over 3 AZs: private /20 subnets, public /24, database /24; **one NAT gateway**; subnet tags `kubernetes.io/role/elb`, `kubernetes.io/role/internal-elb`, `karpenter.sh/discovery = <cluster>`. Gateway endpoints for S3 and DynamoDB. Interface endpoints for ECR API, ECR DKR, ECS and RDS, with a 443 security group. An RDS security group allowing 5432 from the VPC CIDR. | `stack_name`, `vpc_cidr` (a /16 is assumed by the subnet maths), `proj_code`, `proj_env`, `tags` | Network | Database subnets are created but unused (RDS is placed in private subnets). The ECS endpoint is left over from Batch. |
| `eks_core` | `terraform-aws-modules/eks` 21.x: cluster `<proj>-<env>-eks`, public and private endpoint, no managed node groups. Fargate profiles for `kube-system`, `karpenter`, `flux-system` and the external-dns namespace. Addons: CoreDNS (Fargate compute type, 3 replicas), kube-proxy, vpc-cni, aws-ebs-csi-driver (IRSA role), eks-node-monitoring-agent. An access entry giving cluster-admin to an administrator role. Cluster security group tagged for Karpenter discovery. The `karpenter` submodule (controller IRSA role, node role with SSM, CNI and EBS CSI policies, SQS interruption queue and EventBridge rules). A rule allowing the cluster SG to reach the endpoint SG on 443. A CoreDNS HPA (3 to 12 replicas). | `eks_version`, addon versions, `vpc_id`, `vpc_private_subnets`, `vpc_endpoint_sec_group_id`, `sso_admin_role_arn` | Control plane and system plane | Everything system-level runs on Fargate; all workloads run on Karpenter nodes. Karpenter uses IRSA, not EKS Pod Identity, because Pod Identity does not work for pods on Fargate. |
| `eks` (in `services`) | external-dns via `lablabs/eks-external-dns/aws` (IRSA, `policy: sync`, `domainFilters` = the delegated subdomains, TXT registry). Karpenter Helm chart from `oci://public.ecr.aws/karpenter` (controller 1 vCPU / 2 GiB). `EC2NodeClass default`: AMI by name, 120 GiB gp3 root, subnet and SG discovery by tag, IMDSv2. `NodePool default`: categories c, m, r, t; 2 to 32 vCPU; Nitro; generation > 2; amd64; CPU limit; consolidate when empty after 30 s. `NodePool gpu`: g-family `.2xlarge` types, taint `nvidia.com/gpu=true:NoSchedule`, no consolidation. | cluster name and endpoint, OIDC provider, Karpenter queue, controller role and node role, node AMI name, `subdomains` | Node autoscaling and DNS automation | See [section 9](#9-design-weaknesses-to-fix-in-a-rebuild) for the AMI, GPU-pool and drift defects. Better named `karpenter` and `external_dns` as two modules. |
| `flux` | Namespace `flux-system`; Secret `slack-webhook` (key `address`) copied from a pre-existing Secrets Manager secret | none | Flux prerequisites | Does **not** install Flux. Flux is bootstrapped out of band. |
| `subdomain` | Looks up the parent public hosted zone; creates a child hosted zone `<prefix>.<domain>`; NS delegation record in the parent; ACM certificate in **us-east-1** for `<prefix>.<domain>` and `*.<prefix>.<domain>`, DNS-validated | `route53_parent_domain`, `subdomain_prefix` | One DNS zone per site | The certificate is in us-east-1 because the Cognito custom domain is served by CloudFront. In-cluster TLS comes from cert-manager (Flux), not ACM. |
| `auth` | Cognito user pool (email as username, admin-create-only, email recovery), base client, custom domain `id.<env>.<domain>` with the ACM certificate, Route53 alias to the Cognito CloudFront distribution, and a placeholder A record at the subdomain apex | `auth_subdomain_name`, `auth_subdomain_cert_arn`, `proj_code`, `proj_env` | SSO for Argo and Grafana | Cognito refuses a custom domain whose parent does not resolve, hence the placeholder A record. The web app does **not** use Cognito; it has its own Better Auth user store. |
| `monitoring` | Namespace `monitoring`; Cognito client `grafana-client` and groups `grafana-admin`, `grafana-editor`; Secrets Manager copy of the client; random Grafana admin password; Secret `grafana-config`; S3 buckets `<proj>-<env>-loki-chunk` and `<proj>-<env>-loki-ruler`; IRSA ServiceAccount `loki` | `auth_domain`, `domain` (`grafana.<env>.<domain>`), `user_pool_id`, `enable_cognito`, `oidc_provider_arn` | Monitoring prerequisites | The Grafana, Prometheus, Loki and Alloy charts are installed by Flux. With `enable_cognito = false` the client must already exist in Secrets Manager. |
| `argo` | Namespace `argo`; Cognito client `argo-client` and group `argo-users`; Secret `argo-client-secret`; artifact bucket `<proj>-<env>-argo-artifacts` with an IAM user and static key stored as Secret `argo-artifact-read-write`; IRSA ServiceAccount `argo-workflow-sa` (via `service_account`) bound to the chart's `argo-workflows-workflow` Role; Secret `argo-values` holding rendered Helm values (SSO issuer, redirect URL, artifact repository); Secret `db-admin` copied from the RDS master credentials; random Argo DB password (Secret `argo`); Secret `csdr-api` copied from a pre-existing Secrets Manager secret | `domain` (`argo.<env>.<domain>`), `write_bucket_names`, `read_bucket_names`, `version_read_bucket_names`, `user_pool_id`, `db_credentials_secret`, `enable_cognito` | Argo Workflows prerequisites | Argo itself is installed by Flux with `valuesFrom: argo-values`. The Cognito issuer URL has its region hard-coded. The artifact repository uses static keys while workflows use IRSA. |
| `service_account` | IAM policy (list and read on read and write buckets; put and delete on write buckets, optionally under a prefix; optional `GetObjectVersion`); IRSA role via `terraform-aws-modules/iam` `iam-role-for-service-accounts-eks`; optional Kubernetes ServiceAccount annotated with `eks.amazonaws.com/role-arn`; RoleBinding to `argo-workflows-workflow` when the namespace is `argo` | `name`, `namespace`, `oidc_provider_arn`, `read_bucket_names`, `write_bucket_names`, `version_read_bucket_names`, `write_path`, `create_sa`, `max_session_duration` | The IRSA-to-S3 primitive | Used by `argo`, `monitoring` and `web_app`. A cleaned-up version ships in [`examples/terraform/modules/service_account`](../../examples/terraform/modules/service_account/). |
| `rds` | Random master password; Secrets Manager secrets holding the password and a JSON credentials document (`username`, `password`, `engine`, `host`, `port`, `dbname`, `dbInstanceIdentifier`); security group 5432 from the VPC CIDR; `terraform-aws-modules/rds` 6.x, PostgreSQL 17, 100 GB, single-AZ, private subnets, deletion protection, 10-day backups; namespace `db` and ExternalName Service `db-endpoint` pointing at the RDS host | `vpc_id`, `vpc_private_subnets`, `vpc_cidr_block`, `cluster_name` (identifier prefix), `db_instance_class`, `proj_code` (database and master user name) | One shared PostgreSQL for every web-app instance and for Argo's persistence | Per-app databases and roles are **not** created by Terraform; one-shot Argo workflows create them using `db-admin` and `db-endpoint.db.svc.cluster.local`. Storage is the module default (gp2). |
| `web_app` | Namespace `<proj>-<instance>-web-app-ns`; random DB password and Better Auth secret, stored in a Secrets Manager secret; Secret `<proj>-<instance>-web-app-secret`; optional copy of the DB credentials into the `argo` namespace as `<proj>-<instance>-db-web-app-secret`; docs (report PDF) bucket via `s3`; IRSA ServiceAccount `<proj>-<instance>-web-app-sa` writing to the docs bucket and any extra buckets | `proj_env` (used as the **instance** name), `smtp_user_name`, `smtp_password`, `document_bucket_name`, `extra_bucket_names`, `version_read_bucket_names`, `enable_document_bucket_versioning`, `use_argo`, `argo_ns` | One instance of the web app | Instantiated once per site. The Deployment, Services and Ingress come from Flux. Rename `proj_env` to `instance` in a rebuild. |
| `email` | SES domain identity, TXT verification and three DKIM CNAMEs in the site's zone; IAM user with access key and `ses:SendRawEmail`; outputs the SMTP user name and SigV4-derived SMTP password | `domain`, `smtp_user_name` | Outbound mail for one web-app instance | The app sends mail over SMTP only, so SMTP credentials are needed. A new account's SES starts in the sandbox; request production access. |
| `s3` | Bucket with `prevent_destroy`; optional versioning; optional public-read policy (`GetObject`, `GetObjectTagging`, `ListBucket`, `GetBucketLocation` for `*`) with the public-access block lifted; optional CORS (GET, HEAD; headers `range`, `if-match`; expose `etag`) | `bucket_name`, `make_public`, `enable_cors`, `allowed_cors_origins`, `enable_versioning` | Every bucket | The public data bucket must allow CORS from every app origin because the browser reads PMTiles, COGs and Parquet directly (see [../20-deployment/connecting-the-app-to-data.md](../20-deployment/connecting-the-app-to-data.md)). |
| `ecr` | ECR repository `<proj>/<name>` with tag mutability and scan-on-push options; GitHub OIDC role (audience `sts.amazonaws.com`, `sub` matched against a list of subjects) with push and pull on that repository plus `ecr:GetAuthorizationToken` | `repo_name`, `image_tag_mutability`, `image_scan_on_push`, `github_repo_refs`, `github_oidc_provider_arn` | Image registry and CI publish identity | Driven by a list variable (`ecr_repo_list`). The public repositories' roles trust `repo:<org>/<repo>:*`, i.e. any branch, tag or pull request; tighten this. A stricter version ships in [`examples/terraform/modules/github_oidc_ecr`](../../examples/terraform/modules/github_oidc_ecr/). The GitHub OIDC provider is pre-existing and passed in by ARN. |
| `batch` and `batch/job_def` | `terraform-aws-modules/batch`: Fargate and Fargate Spot compute environments, two job queues, one job definition with a job role on the data bucket | `batch_name`, `container_image`, `container_environment` | **Legacy.** The pre-EKS processing path | Unused since processing moved to Argo Workflows. Retry and timeout settings sit inside `container_properties`, where AWS ignores them. **Recommendation: do not rebuild it.** |
| `tenant` (recommended; the reference now has one, checked 2026-11-24) | Per tenant: subdomain and certificate, SES identity, web-app instance, private and public buckets, worker namespace and workload-key Secrets, ECR repositories and GitHub OIDC roles (via `github_oidc_role`); a tenant Argo namespace with its own IRSA ServiceAccount when the tenant runs Argo pipelines | `tenants` map (see [section 10](#10-tenant-overlays-and-the-recommended-multi-tenant-design)) | Add a project or client without editing shared files | Replaces hand-added module instances and hand-edited CORS and DNS lists. Introduced in the reference by an in-state `moved`-block refactor ([section 10.3](#103-recommended-design)). |

## 4. Providers

| Stack | Providers | Notes |
|---|---|---|
| `bootstrap`, `core` | `hashicorp/aws` 6.x | `allowed_account_ids = [<account-id>]` on every AWS provider, to refuse a wrong-account apply |
| `services` | `aws`, an aliased `aws` in us-east-1 (ACM for Cognito, ECR Public token), `kubernetes`, `helm`, `kubectl` | Kubernetes-side providers use the `core` outputs and an `aws_eks_cluster_auth` token |

The reference repository mixes AWS provider 5.x and 6.x across stacks and uses
`gavinbunney/kubectl`, which is unmaintained. Use one AWS provider major everywhere and use
`alekc/kubectl` or `kubernetes_manifest`.

## 5. The Terraform-to-Flux contract

Flux HelmReleases and Kustomizations reference these objects by name. Terraform must create them
before Flux reconciles, and a rebuilt Flux repository must use exactly these names (or both sides
must change together). This is the most important interface between the two repositories.

| Namespace | Kind | Name | Keys / content | Created by | Consumed by (Flux side) |
|---|---|---|---|---|---|
| `argo` | Secret | `argo-values` | `values.yaml`: `server.sso` (Cognito issuer, client secret refs, redirect `https://argo.<env>.<domain>/oauth2/callback`, scopes, `customGroupClaimName: cognito:groups`, `rbac.enabled`), `artifactRepository.s3` (bucket, region, endpoint, key refs, `archiveLogs: true`) | `argo` | argo-workflows HelmRelease `valuesFrom` |
| `argo` | Secret | `argo-client-secret` | `client-id`, `client-secret` | `argo` | Argo server SSO (referenced from `argo-values`) |
| `argo` | Secret | `argo-artifact-read-write` | `access-key`, `secret-key` | `argo` | Artifact repository (referenced from `argo-values`). Replace with IRSA, see section 9. |
| `argo` | Secret | `db-admin` | `username`, `password` (RDS master) | `argo` | One-shot database-creation workflows |
| `argo` | Secret | `argo` | `username` (`argo`), `password` | `argo` | Argo controller `persistence.postgresql` |
| `argo` | Secret | `csdr-api` | `csdr-api-hostname`, `csdr-api-key` (from Secrets Manager JSON keys `CSDR_API_HOSTNAME`, `CSDR_API_KEY`) | `argo` | Provenance steps in WorkflowTemplates, mapped to env `CSDR_API_HOSTNAME` and `CSDR_API_KEY` |
| `argo` | Secret | `<proj>-<instance>-db-web-app-secret` | `username`, `password` | `web_app` (`use_argo = true`) | Database-creation workflow for that instance |
| `argo` | ServiceAccount | `argo-workflow-sa` | Annotation `eks.amazonaws.com/role-arn`; RoleBinding to Role `argo-workflows-workflow` | `argo` via `service_account` | `serviceAccountName` of every WorkflowTemplate |
| `monitoring` | Secret | `grafana-config` | `admin_user`, `admin_password`, `client_id`, `client_secret`, `values.yaml` (generic OAuth to Cognito, group-to-role mapping) | `monitoring` | kube-prometheus-stack HelmRelease `valuesFrom` and Grafana `existingSecret` |
| `monitoring` | ServiceAccount | `loki` | IRSA to the two Loki buckets | `monitoring` via `service_account` | Loki HelmRelease (`serviceAccount.create: false`) |
| `<proj>-<instance>-web-app-ns` | Secret | `<proj>-<instance>-web-app-secret` | `db_username`, `db_password`, `better_auth_secret`, `smtp_user_name`, `smtp_password`, `docs_bucket`, `docs_bucket_region` | `web_app` | App Deployment env (`DATABASE_USER`/`PASSWORD`, `BETTER_AUTH_SECRET`, `SMTP_*`, `S3_BUCKET_NAME`, `AWS_REGION`) |
| `<proj>-<instance>-web-app-ns` | ServiceAccount | `<proj>-<instance>-web-app-sa` | IRSA to the docs bucket | `web_app` via `service_account` | App Deployment `serviceAccountName` |
| `db` | Service (ExternalName) | `db-endpoint` | Port 5432, external name = RDS host | `rds` | App `DATABASE_HOST=db-endpoint.db.svc.cluster.local`, DB workflows, the port-forward relay |
| `flux-system` | Secret | `slack-webhook` | `address` | `flux` | Flux notification `Provider` |

Namespaces created by Terraform: `argo`, `monitoring`, `db`, `flux-system`, `karpenter`, the
external-dns namespace and one `<proj>-<instance>-web-app-ns` per instance. A Flux Kustomization
with `prune: true` must not also own these namespaces, or deleting a Flux path would delete
Terraform-managed secrets.

Coupling to remember: the RoleBinding points at the Role `argo-workflows-workflow`, which only
exists because the Flux HelmRelease is named `argo-workflows`. Renaming the release breaks workflow
permissions.

Known issue (inferred, verify against your Flux repository): the `web_app` module writes
`db_username = <proj>_<instance>_web_app` into the app's secret but `username = webapp` into the
copy in the `argo` namespace. Whichever one the database-creation workflow uses must match what the
app Deployment reads. In a rebuild, generate the user name once and write it to both secrets.

### 5.1 Secrets that must exist in Secrets Manager before apply

Terraform reads these with `aws_secretsmanager_secret_version` data sources, so `plan` fails if they
are missing. Names and JSON shapes are in
[examples/terraform/secrets-manager-prereqs.md](../../examples/terraform/secrets-manager-prereqs.md).

| Secret (recommended name) | Shape | Read by |
|---|---|---|
| `<proj>/<env>/flux/slack-webhook` | plain string: Slack incoming-webhook URL | `flux` |
| `<proj>/<env>/argo/csdr-api` | JSON `{"CSDR_API_HOSTNAME": "...", "CSDR_API_KEY": "..."}` | `argo` |
| `<proj>/<env>/argo/oidc-client` | OIDC client ID and secret | `argo`, only when `enable_cognito = false` |
| `<proj>/<env>/grafana/oidc-client` | OIDC client ID and secret | `monitoring`, only when `enable_cognito = false` |

The legacy Batch stack also reads a GitHub deploy key; skip it in a rebuild.

Other prerequisites that Terraform reads but does not create: the Route53 public hosted zone for
`<domain>`, the IAM OIDC provider for `token.actions.githubusercontent.com`, and the administrator
role that gets the EKS access entry.

## 6. Inputs a new deployer must choose

| Input | Where used | Notes |
|---|---|---|
| AWS account ID | `allowed_account_ids` in every stack | Guard against wrong-account applies |
| Region | All stacks | us-east-1 is also used for the Cognito certificate and the ECR Public token |
| `proj_code`, `proj_env` | All names: `<proj>-<env>-env`, cluster `<proj>-<env>-eks`, buckets, roles | S3 names are global; pick a distinctive `<proj>` |
| VPC CIDR | `core` | A /16; subnets are carved as private /20 x3, public /24 x3, database /24 x3 |
| Administrator role ARN | `core` EKS access entry | Usually the IAM Identity Center administrator role; any principal works |
| EKS and addon versions, node AMI | `core`, `services` | Keep the Karpenter `amiFamily` consistent with the AMI |
| Parent domain | `services` | Existing Route53 public zone. Subdomain prefixes: `<env>` (with `id.`, `argo.`, `grafana.` under it), one per extra site or tenant |
| GitHub organisation, repositories, branches | `ecr_repo_list`, OIDC subjects | Plus the GitHub OIDC provider ARN |
| Pre-created Secrets Manager secrets | `flux`, `argo` | Section 5.1 |
| RDS instance class | `rds` | `db.t4g.medium` is enough for a small deployment |
| Bucket names | `s3`, `argo`, `monitoring`, `web_app` | Data, public data, per-tenant, docs per instance, Argo artifacts, Loki x2 |
| Flux repository URL, branch, path | `flux bootstrap` (outside Terraform) | Document the reconciled branch in the infrastructure repository README |
| SMTP user names and sender domains | `email` | One per web-app instance |
| Slack webhook URL | `<proj>/<env>/flux/slack-webhook` secret | Use a dummy URL if you do not use Slack |

Every input, with placeholder values, is in
[examples/terraform/variables.example.tfvars](../../examples/terraform/variables.example.tfvars).

## 7. Footprint

For one environment with a few web-app instances and no processing running:

| Item | Shape |
|---|---|
| EKS | One cluster, public and private endpoint, no managed node groups |
| Fargate | About 10 to 12 system pods: CoreDNS (3 or more), the Karpenter controller (1 vCPU / 2 GiB), the Flux controllers, external-dns |
| EC2 | A handful of small spot nodes launched by Karpenter for the web apps, Argo, monitoring and ingress; GPU nodes only on demand |
| Network | One NAT gateway, S3 and DynamoDB gateway endpoints, four interface endpoints across three AZs, one internet-facing load balancer created by the ingress controller (not by Terraform) |
| Database | One single-AZ RDS PostgreSQL (`db.t4g.medium`, 100 GB) |
| Registry, identity, DNS | A few ECR repositories, one Cognito user pool, one SES identity per site, one parent and several child hosted zones |

## 8. Cost notes

Order of magnitude from public on-demand list prices (USD per month, before data transfer and
processing bursts). These are estimates, not billed figures.

| Item | Approximate monthly |
|---|---|
| EKS control plane | ~75 |
| Fargate system pods | 80 to 150 |
| Spot worker nodes (baseline) | 60 to 120 |
| NAT gateway | 45 plus data processing |
| Interface endpoints (4 services x 3 AZs) | ~110 |
| RDS `db.t4g.medium` + 100 GB | 75 to 85 |
| Load balancer | ~20 |
| S3, ECR, Route53, Secrets Manager, CloudWatch | 20 to 40 |
| **Baseline total** | **roughly 450 to 650** |

GPU NodePools are the main burst risk: a g5 or g6 `.2xlarge` costs on the order of a dollar per
hour on demand, and the reference GPU pool never consolidates.

Easy savings:

- Drop the ECS and RDS interface endpoints (Batch-era and rarely used). Keep the ECR endpoints only
  if image pulls through the NAT are significant.
- Release unassociated Elastic IPs; they are billed.
- Do not build the Batch stack.
- Run CoreDNS on Karpenter nodes instead of Fargate if a node is always up anyway. Karpenter itself
  must stay off the nodes it manages (Fargate or a tiny managed node group).
- Set an explicit CPU limit on the default NodePool and a real `nvidia.com/gpu` limit and
  consolidation on the GPU pool.
- Use gp3 for RDS storage and right-size the instance after observing load.

## 9. Design weaknesses to fix in a rebuild

| Weakness | Effect | Fix |
|---|---|---|
| State bucket name hard-coded in every `backend` block and `terraform_remote_state` block | Cannot reuse the code in another account | Use an empty `backend "s3" {}` with `-backend-config` files, and pass the state bucket to remote-state blocks as a variable. See [examples/terraform/repo-layout.md](../../examples/terraform/repo-layout.md#partial-backend-configuration). |
| Static IAM keys for Argo artifacts and SMTP | Long-lived credentials in Kubernetes Secrets | Argo: set `useSDKCreds: true` in the artifact repository and give the Argo server, controller and workflow ServiceAccounts IRSA access to the artifact bucket. SMTP: the app only speaks SMTP, so keep one IAM user per instance, restrict `ses:SendRawEmail` with a `ses:FromAddress` condition, and rotate. |
| Short, account-global Secrets Manager names with no project or environment prefix, hard-coded in modules | A second environment in the same account collides; deleted secrets block re-creation during the recovery window | Prefix every name with `<proj>/<env>/` and pass names in as variables. |
| `EC2NodeClass` uses `amiFamily: AL2` with an Ubuntu EKS AMI, and mapped the 120 GiB volume to `/dev/xvda` | The block device mapping named a device the AMI does not use as root, so nodes booted on the AMI's 20 GiB root volume (about 16.6 GB allocatable ephemeral storage) and pods were evicted for disk pressure. **Confirmed and fixed (checked 2026-11-24):** the AMI's root device is `/dev/sda1`; mapping `/dev/sda1` with `rootVolume: true` raised new nodes to about 110 GB allocatable ephemeral storage. `amiFamily: AL2` with the Ubuntu AMI remains a mismatch. | Read the root device name from the AMI (`aws ec2 describe-images --image-ids <ami-id> --query 'Images[0].RootDeviceName'`), map exactly that name, and set `rootVolume: true` on the mapping so Karpenter treats it as the root volume. After the apply, check new nodes: `kubectl get nodes -o custom-columns='N:.metadata.name,E:.status.allocatable.ephemeral-storage'`. Existing nodes keep the old disk until Karpenter drift replaces them; give always-on pods SIGTERM handling and a PodDisruptionBudget rather than `karpenter.sh/do-not-disrupt`, which would block that replacement. Better still, use `amiFamily: AL2023` or `Bottlerocket` with `amiSelectorTerms: [{alias: ...}]`. |
| GPU NodePool lists `g4.2xlarge` (not a real type; `g4dn.2xlarge` intended), sets `limits.gpu` (*inferred* ineffective; the resource name is `nvidia.com/gpu`) and `consolidateAfter: Never` | Unbounded, never-consolidated GPU spend | Fix the type, set `limits: {"nvidia.com/gpu": N}`, consolidate when empty. |
| Karpenter Helm release passes an ECR Public token that changes every run | Permanent plan drift, so every apply touches Karpenter | Drop `repository_username`/`repository_password`; ECR Public allows anonymous pulls. |
| Public EKS endpoint open to `0.0.0.0/0` | Larger attack surface | Restrict `cluster_endpoint_public_access_cidrs` or go private-only with a VPN or SSM bastion. |
| One monolithic `services` state | Every tenant or app change plans against all shared infrastructure; unrelated drift forces `-target` applies | Split into `platform` (shared) and one state per tenant. |
| Per-object-version IAM pins (a derived project deployment encoded each released data object's S3 version ID in an IAM policy) | Every data release becomes an infrastructure PR plus a manual apply, and hits the 6,144-character managed-policy limit | Keep release pinning in the data layer (manifests, S3 Object Lock or per-release prefixes). Grant by content-addressed prefix and verify content hashes in the consuming workflow; the derived project replaced its pins this way (checked 2026-11-24). See the `github_oidc_role` shape in [section 10.3](#103-recommended-design). |
| RDS master credentials copied into the shared `argo` namespace | Every workflow that can read secrets in `argo` has database superuser | Create tenant databases from a separate, tightly scoped namespace or a one-off Job, and delete `db-admin` afterwards. |
| external-dns allowed on every hosted zone (`policy_allowed_zone_ids = ["*"]`) | It can modify unrelated zones in the account | Pass the delegated zone IDs. |
| Cognito issuer region hard-coded in the `argo` module | Breaks in any other region | Derive it from the provider region. |
| `web_app` uses `proj_env` as the instance name | Confusing names, and secret names collide across environments | Add an explicit `instance` variable. |
| No plan or apply in CI; applies run from laptops | Drift and unreviewed applies | Add a PR plan job and a protected-branch apply job using a GitHub OIDC role scoped to the infrastructure repository. |
| Provider major versions differ per stack; unmaintained `kubectl` provider | Upgrade friction | One AWS provider major; `alekc/kubectl` or `kubernetes_manifest`. |
| Unused database subnets, Batch stack, Batch-era VPC endpoints | Cost and clutter | Remove. |

**Lesson: keep the README current.** The reference repository's README still describes an earlier
layout (`network`, `repositories`) and a `prod` environment that do not exist, and says nothing
about EKS, Flux, the pre-created secrets or the DNS prerequisites. An agent following it would fail.
Treat the README, the stack list and the Terraform-to-Flux contract as code: update them in the
same pull request as the change.

## 10. Tenant overlays and the recommended multi-tenant design

### 10.1 The pattern as observed

A derived project deployment (a private client deployment that reuses the framework) was added to
the shared environment like this:

1. Same account, cluster, RDS instance, Cognito pool and Argo installation; no separate state.
2. Extra instances of shared modules in the shared `services` root: a delegated subdomain and
   certificate (also appended to the external-dns `domainFilters`), an SES identity, a web-app
   instance with its own namespace and docs bucket, a private versioned bucket and a public
   versioned bucket with CORS limited to the project's origin. The shared Argo workflow
   ServiceAccount was granted access to the project buckets, and the project origin was appended to
   the shared public bucket's CORS list.
3. CI identities via GitHub OIDC with no static keys, each trusting one exact
   `repo:<org>/<repo>:ref:refs/heads/<protected-branch>` subject: immutable, scanned ECR
   repositories for the project's own images, plus roles for its release pipeline and test-fixture
   reads. Each extra role was gated by `count` on a non-empty input map.
4. Release inputs held as data: a JSON tfvars file mapping S3 object keys to exact version IDs,
   rendered into IAM policies.
5. An opt-in bridge copying an app-issued credential from Secrets Manager into the `argo`
   namespace, behind a feature flag and a precondition.
6. Offline, plan-only `terraform test` files per module (fake credentials, `override_resource` for
   computed ARNs), run in CI. **Keep this practice**; it is the best part of the pattern.
7. Process notes describing targeted applies and why unrelated drift was left unapplied.

### 10.2 Weaknesses

- The project's name and identifiers are spread through shared files (CORS lists, Argo bucket lists,
  output filters, module variables), and the project-specific modules hard-code the account,
  bucket, repository and hostname. They cannot be reused for a second tenant.
- The shared monolithic state means every tenant change plans against all shared infrastructure.
- Tenant isolation is by IAM bucket scoping only. All tenants' workflows run in one `argo`
  namespace that also holds the database master credentials.
- IAM-encoded per-object pins created dozens of tiny pull requests, each needing a manual apply.

### 10.3 Recommended design

```mermaid
flowchart LR
  subgraph PUB["Public or shared module repository"]
    M1[modules/vpc, eks_core, karpenter, ...]
    M2[modules/service_account]
    M3[modules/github_oidc_role, github_oidc_ecr]
    M4[modules/tenant]
  end
  subgraph PRIV["Private overlay repository (per organisation)"]
    E1["envs/ENV/core"]
    E2["envs/ENV/platform"]
    E3["envs/ENV/tenants/TENANT (one state each)"]
    T["tenants.auto.tfvars / per-tenant tfvars"]
  end
  M1 --> E1
  M1 --> E2
  M4 --> E3
  T --> E3
  E1 -->|remote state| E2
  E2 -->|remote state| E3
```

- A `modules/tenant` module, called once per tenant, either from a `tenants = { <name> = {...} }`
  map in the platform state or from one state per tenant that reads `core` and `platform` outputs.
  It creates: subdomain and certificate, SES identity, web-app instance, private and public buckets
  (versioning on, CORS to the tenant origin), a tenant Argo namespace with its own IRSA
  ServiceAccount (no shared admin DB secret), tenant ECR repositories, and GitHub OIDC roles from a
  generic `github_oidc_role` module taking `subjects` and `policy_json`.
- Shared lists (external-dns `domainFilters`, public-bucket CORS origins, Argo bucket grants) are
  computed from the tenant map, never hand-edited.
- Release pinning lives in the app and data layer, not IAM.
- Private tenant configuration (tfvars, fixtures, runbooks) lives in a private overlay repository
  that consumes the shared modules by git ref (`source = "git::https://github.com/<org>/<modules-repo>.git//modules/tenant?ref=vX.Y.Z"`),
  so the shared repository carries no tenant names.

#### Recommended first step: an in-state refactor with `moved` blocks

Before splitting state, move the tenant's existing resources into `modules/tenant` inside the
state they already live in. A derived project deployment did this (checked 2026-11-24): no
cross-state `terraform state mv`, no recreate, and the shared files lost every tenant identifier.

1. Write `modules/tenant` so it creates exactly what the hand-added module instances created,
   with the same names and arguments. Add `variable "tenants"` (a map of objects) and
   `module "tenant" { for_each = var.tenants ... }` in the root. Put tenant-named values only in
   a tenant tfvars file.
2. Compute the shared lists from the map, in the same order as before, so they plan as no change:
   for example `allowed_cors_origins = concat([<platform origins>], local.tenant_origins)`, the
   same for external-dns `domainFilters` and any shared bucket-grant lists.
3. Add a `moved.tf` with one block per moved module or resource:

   ```hcl
   moved {
     from = module.web_app_<tenant>
     to   = module.tenant["<tenant>"].module.web_app
   }
   moved {
     from = module.ecr["<tenant-app-repo>"]
     to   = module.tenant["<tenant>"].module.ecr["app"]
   }
   ```

4. Plan. The goal is a **zero-diff refactor**: every moved resource shows only `has moved to`, and
   any other line is either a change you intended in the same pull request or a bug in the module.
   Read the plan for shared resources (CORS, DNS filters, shared IAM) and stop if any changes.
5. Apply with `-target` only if unrelated drift forces it. Terraform requires **both the old and
   the new address** of every moved resource in the target list, for example
   `-target='module.tenant["<tenant>"]' -target='module.web_app_<tenant>' -target='module.ecr["<tenant-app-repo>"]'`.
   Re-plan with the same targets and confirm the counts before applying.
6. Keep `moved.tf` until every workspace that holds the state has applied once, then delete it in a
   later pull request.

Gotchas seen: a child module that declares its own `provider` block cannot be called with
`for_each`; replace the block with `configuration_aliases` in `required_providers` and pass the
provider in. Once the tenant is a module instance, splitting it into its own state (phase 2) is a
separate, optional step.

#### `github_oidc_role`: one generic CI role module

The derived project's CI roles now come from one small module (checked 2026-11-24). Its shape:

| Input or rule | Behaviour |
|---|---|
| `role_name` | Stable; external CI references it. Validated as an IAM role name. |
| `subjects` | Exact token subjects: `repo:<org>/<repo>:ref:refs/heads/<branch>`, the immutable `repo:<org>@<org-id>/<repo>@<repo-id>:ref:...` form, or `repo:<org>/<repo>:environment:<name>`. Validation refuses an empty list, anything not starting with `repo:`, and anything ending in `:*` or `:pull_request`. The trust condition uses `StringEquals`. |
| `allow_wildcard_subjects` | Default `false`. A precondition fails the plan if a subject contains `*` unless this is set deliberately (for example `ref:refs/tags/v*`), which switches the test to `StringLike`. |
| `policy_json` | One customer-managed policy. Grant data access by **content-addressed prefix** (keys that contain the sha256 of the content) and verify the hash in the consuming workflow, instead of listing per-object version IDs. A release then changes data, not IAM. |
| Policy size guard | A precondition measures `length(jsonencode(jsondecode(var.policy_json)))` (IAM counts without whitespace) and fails the plan above 6,144 characters, with a message to grant by prefix instead. |
| Audience | Always `sts.amazonaws.com`; the GitHub OIDC provider ARN is passed in and validated. |
| Tests | Plan-only `terraform test` files cover the subject validation, the wildcard precondition and the size guard. |

Switching from version pins to prefix grants cannot break a consumer that already works: a prefix
grant is a superset of the pinned versions. Check that the consumers verify hashes before relying
on the prefix alone.

#### ECR lifecycle: protect releases first

ECR evaluates each image against the first rule (lowest priority number) that selects it, and only
that rule. Order the rules so releases are never expired by a count rule (reference, checked
2026-11-24):

| Priority | Selection | Action | Why |
|---|---|---|---|
| 1 | `tagStatus: tagged`, `tagPrefixList: ["v"]`, `imageCountMoreThan` a high number (for example 1000) | expire beyond that count | Release tags (`v0.3.2`) match this rule and so never reach rule 3. One rule per release prefix. |
| 2 | `tagStatus: untagged`, `sinceImagePushed` 14 days | expire | Old builds and orphaned manifests. ECR does not expire an image that a tagged image index still references. |
| 3 | `tagStatus: tagged`, `tagPatternList: ["*"]`, `imageCountMoreThan` N (for example 100) | expire | Bounds CI build tags. **Every digest or tag Flux deploys must be among the newest N tagged images**, or the next node that pulls it fails. |

Before the first apply on an existing repository, run `aws ecr start-lifecycle-policy-preview` and
confirm that nothing a manifest, template default or `CronWorkflow` still references would be
expired. The generic [github_oidc_ecr](../../examples/terraform/modules/github_oidc_ecr/) example
has only the untagged rule; add rules 1 and 3 when you adopt it.

Suggested `tenants` entry shape:

```hcl
tenants = {
  "<proj>" = {
    subdomain_prefix   = "<proj>"            # <proj>.<domain>
    web_app_instances  = ["<proj>"]
    public_bucket      = true
    private_bucket     = true
    ecr_repos = {
      "<proj>-app" = { subjects = ["repo:<org>/<proj>-app:ref:refs/heads/main"] }
    }
    smtp_sender_domain = "<proj>.<domain>"
  }
}
```

See [../20-deployment/new-project-deployment.md](../20-deployment/new-project-deployment.md) for
the procedure and
[../20-deployment/shared-infra-change-management.md](../20-deployment/shared-infra-change-management.md)
for change control on shared infrastructure.

---

## Related

- [../20-deployment/aws-eks.md](../20-deployment/aws-eks.md): build procedure that follows this spec
- [cluster-flux-argo.md](cluster-flux-argo.md): what Flux installs on top of this infrastructure
- [../20-deployment/secrets-and-identity.md](../20-deployment/secrets-and-identity.md): identities and secrets across all components
- [../../examples/terraform/README.md](../../examples/terraform/README.md): example layout, tfvars and modules
- [../00-overview/architecture.md](../00-overview/architecture.md): where the infrastructure sits in the whole system
- [../00-overview/cloud-portability.md](../00-overview/cloud-portability.md): non-AWS equivalents
- [../20-deployment/shared-infra-change-management.md](../20-deployment/shared-infra-change-management.md): applying changes safely to a shared environment
