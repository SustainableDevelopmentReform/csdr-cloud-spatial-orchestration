# 20 Deployment

How to stand up and connect a deployment, in each tier, and how to run a shared platform safely.

| Document | Use it to |
|---|---|
| [deployment-tiers.md](deployment-tiers.md) | Choose between laptop, single VM and Kubernetes |
| [local-development.md](local-development.md) | Run the app and toolkit on one machine and register a run |
| [single-vm.md](single-vm.md) | Deploy app plus processing on one VM with S3 |
| [aws-eks.md](aws-eks.md) | Build the full AWS deployment from zero: Terraform, Flux, Argo, app, first workflow |
| [connecting-the-app-to-data.md](connecting-the-app-to-data.md) | Make data processed anywhere loadable by any app instance: bucket policy, CORS, URLs, PMTiles origins, API registration |
| [secrets-and-identity.md](secrets-and-identity.md) | Every identity and secret, who holds it, how to issue and rotate |
| [new-project-deployment.md](new-project-deployment.md) | Derive a project-specific deployment: repositories, configure versus fork, tenant additions |
| [shared-infra-change-management.md](shared-infra-change-management.md) | Rules for pull requests and applies on the shared Terraform and Flux repositories |
