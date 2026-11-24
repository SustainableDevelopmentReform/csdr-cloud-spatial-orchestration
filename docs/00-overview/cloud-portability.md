# Cloud portability

**Purpose.** State plainly that this guide is AWS-specific, and give the translation table a
deployer on another cloud would start from.
**Read this when** you are asked to deploy on Google Cloud or Azure, or to judge how locked-in the
framework is.

## Position

The framework is built and operated on AWS, and this guide documents AWS. The application code is
not AWS-specific: the toolkit reads and writes object storage through `obstore` and the standard
AWS credential chain, the app uses the S3 API for report PDFs and plain HTTPS for data, and
everything else is Kubernetes, Postgres and containers. The infrastructure layer (Terraform) and the
identity wiring (IRSA, GitHub OIDC, SES, Cognito) are where AWS specifics live.

Two code-level AWS assumptions exist today and would need a small change for another cloud
(checked 2026-11):

- The app rewrites `s3://bucket/key` to `https://bucket.s3.amazonaws.com/key` in the browser. On
  another store, record full `https://` URLs on runs instead of `s3://` URLs.
- The toolkit's SedonaDB reads of boundaries and vector partitions are hard-coded to unsigned
  access in one AWS region. Use local paths or a public HTTPS-reachable store, or patch the
  region/endpoint handling.

## Translation table

Do not treat this as a design. It is a list of the equivalent managed services to evaluate.

| Role in the framework | AWS (documented here) | Google Cloud | Microsoft Azure |
|---|---|---|---|
| Kubernetes control plane | EKS | GKE | AKS |
| Node autoscaling on spot | Karpenter, spot instances | GKE node auto-provisioning, Spot VMs | AKS cluster autoscaler or Karpenter provider, Spot VMs |
| Pod cloud identity | IRSA or EKS Pod Identity | Workload Identity | Workload Identity (federated credentials) |
| CI cloud identity | GitHub OIDC to IAM role | GitHub OIDC to Workload Identity Federation | GitHub OIDC to Entra ID federated credential |
| Object storage | S3 | Cloud Storage | Blob Storage |
| Managed Postgres with PostGIS | RDS for PostgreSQL | Cloud SQL for PostgreSQL | Azure Database for PostgreSQL Flexible Server |
| Container registry | ECR | Artifact Registry | Azure Container Registry |
| DNS and certificates | Route53, ACM, cert-manager | Cloud DNS, cert-manager | Azure DNS, cert-manager |
| Transactional email | SES | third-party SMTP | Azure Communication Services or third-party SMTP |
| Operator SSO for Argo and Grafana | Cognito | Identity Platform or Google Workspace OIDC | Entra ID |
| Secrets | Secrets Manager | Secret Manager | Key Vault |
| Infrastructure as code | Terraform (AWS provider) | Terraform (google provider) | Terraform (azurerm provider) |

What does not change: Flux, Argo Workflows, cert-manager, ingress-nginx, the monitoring stack, the
app image, the toolkit image, the data model, the API, the provenance format, and the
`WorkflowTemplate` pattern.

## Related

- [architecture.md](architecture.md)
- [../10-components/infrastructure-terraform.md](../10-components/infrastructure-terraform.md)
