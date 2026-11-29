# AGENTS.md: index for agentic workers

You are reading the entry point of the **CSDR Cloud Spatial orchestration guide**. This repository
is documentation and examples. It tells you how the framework (processing toolkit, web app and API,
AWS infrastructure, Kubernetes GitOps) fits together, how to deploy it in three tiers, how to
process data correctly, how to derive a project deployment, and how to build on the API. The code is
in other repositories.

## Ground rules

1. **Assume the two public repositories are available beside this one** as
   `../csdr-cloud-spatial` and `../csdr-cloud-spatial-app`. If not, clone them:
   ```bash
   git clone https://github.com/SustainableDevelopmentReform/csdr-cloud-spatial.git ../csdr-cloud-spatial
   git clone https://github.com/SustainableDevelopmentReform/csdr-cloud-spatial-app.git ../csdr-cloud-spatial-app
   ```
2. **Do not assume the private repositories are available.** `csdr-cloud-spatial-terraform` and
   `csdr-cloud-spatial-flux` are specified here well enough to rebuild. If you do have them, treat
   their contents as sensitive and never copy identifiers into this repository.
3. **Verify before relying.** Every factual claim carries a "checked" date and commit. If the public
   repositories have moved past those commits, confirm the claim in code before acting on it.
4. **Never put secrets or private identifiers anywhere.** See `CONTRIBUTING.md` for the scrub rules
   and the placeholder vocabulary (`<org>`, `<proj>`, `<env>`, `<region>`, `<data-bucket>`, ...).
5. **Read-only by default** against AWS, clusters and live app instances until a playbook step
   says otherwise. Cloud resources cost money and some actions are irreversible.
6. **Start from a playbook** when one matches your task. Playbooks are checklists that link to the
   detail; execute in order and stop at the first failing check.

## Start here by task

| Task | Start |
|---|---|
| Understand the framework | [docs/00-overview/architecture.md](docs/00-overview/architecture.md), then [data-model.md](docs/00-overview/data-model.md) |
| Get a working local environment | [docs/60-playbooks/playbook-local-end-to-end.md](docs/60-playbooks/playbook-local-end-to-end.md) |
| Deploy for a team | [docs/20-deployment/deployment-tiers.md](docs/20-deployment/deployment-tiers.md), then [single-vm.md](docs/20-deployment/single-vm.md) or [playbook-new-aws-deployment.md](docs/60-playbooks/playbook-new-aws-deployment.md) |
| Rebuild the private Terraform repository | [docs/10-components/infrastructure-terraform.md](docs/10-components/infrastructure-terraform.md), [docs/20-deployment/aws-eks.md](docs/20-deployment/aws-eks.md), [examples/terraform/](examples/terraform/) |
| Rebuild the private Flux repository | [docs/10-components/cluster-flux-argo.md](docs/10-components/cluster-flux-argo.md), [examples/flux/](examples/flux/), [examples/argo/](examples/argo/) |
| Run a queue worker on the cluster | [examples/flux/worker-deployment.yaml](examples/flux/worker-deployment.yaml), then [compute-placement.md](docs/30-processing/compute-placement.md#queue-rule) |
| Make processed data appear in an app instance | [docs/20-deployment/connecting-the-app-to-data.md](docs/20-deployment/connecting-the-app-to-data.md) |
| Run a dataset, boundary or product | [docs/30-processing/running-a-workflow.md](docs/30-processing/running-a-workflow.md) |
| Decide where a job should run | [docs/30-processing/compute-placement.md](docs/30-processing/compute-placement.md) |
| Add a new dataset, boundary set or indicator | [docs/60-playbooks/playbook-add-dataset-and-product.md](docs/60-playbooks/playbook-add-dataset-and-product.md) |
| Write or change an Argo template | [docs/30-processing/workflow-templates.md](docs/30-processing/workflow-templates.md), [examples/argo/](examples/argo/) |
| Publish templates with provenance | [docs/30-processing/publishing-workflows-with-provenance.md](docs/30-processing/publishing-workflows-with-provenance.md) |
| Understand how provenance flows today, end to end | [docs/30-processing/provenance-flow-today.md](docs/30-processing/provenance-flow-today.md) |
| Let users add data through the app | [docs/30-processing/generic-data-ingestion.md](docs/30-processing/generic-data-ingestion.md) |
| Stand up a project deployment on shared infrastructure | [docs/60-playbooks/playbook-new-project-deployment.md](docs/60-playbooks/playbook-new-project-deployment.md) |
| Customise the interface in a fork | [docs/40-app-customisation/customising-the-interface.md](docs/40-app-customisation/customising-the-interface.md) |
| Change the shared Terraform or Flux repository | [docs/60-playbooks/playbook-infra-change.md](docs/60-playbooks/playbook-infra-change.md) |
| Build an application on the API | [docs/60-playbooks/playbook-downstream-app.md](docs/60-playbooks/playbook-downstream-app.md) |
| Manage identities and secrets | [docs/20-deployment/secrets-and-identity.md](docs/20-deployment/secrets-and-identity.md) |
| Check what is current and what is planned | [docs/00-overview/status-and-roadmap.md](docs/00-overview/status-and-roadmap.md) |

## Facts you should hold before doing anything

- The toolkit **only creates runs and outputs**. Datasets, geometries (boundaries), products and
  indicators are created first in the app; their IDs are CLI inputs. After the toolkit registers a
  run you must still call `set-as-main-run`, `refresh-summary` (products) and set visibility.
- The API base is `/api/v0`; OpenAPI at `/api/v0/doc`; auth header `x-api-key`; optional
  `x-sdf-active-organization-id`. Production writes need the key owner to have 2FA enabled.
- The app stores **URLs**, the browser fetches **files**. Data must be anonymously readable over
  HTTPS with CORS for the app origin; `s3://` is rewritten to `https://<bucket>.s3.amazonaws.com/`;
  `PMTILES_ALLOWED_ORIGINS` must list the exact origin or PMTiles URLs are rejected.
- Provenance is mandatory and self-describing: `IMAGE_REPO` and `IMAGE_TAG` must be set or every
  command fails at its end; each step writes `/tmp/provenance-steps/step-NNNN.json`; the provenance
  step writes `<file>.provenance.json` beside the data and posts the run.
- Processing may run on a laptop, a VM or Argo on Kubernetes. The record is the same. Small or
  trivial steps belong off-cluster; fan-out belongs on-cluster, batched to minutes of work per pod;
  queue polling belongs in a long-running poller, never a per-minute cron.
- Flux reconciles **one** deploy branch; merging there deploys within a minute. Terraform in the
  reference setup is applied manually; merging does not deploy.
- Reference public deployment: `https://data.dev.sd17.org` (checked 2026-11, app v0.3.3,
  toolkit `f6cda09`).

## Complete index

### Root

| File | Purpose |
|---|---|
| [README.md](README.md) | Human overview. Agents skip it. |
| [AGENTS.md](AGENTS.md) | This index. |
| [CLAUDE.md](CLAUDE.md) | Pointer to this index for Claude Code. |
| [CONTRIBUTING.md](CONTRIBUTING.md) | Writing rules, placeholders, scrub rules, update process. |
| [LICENSE](LICENSE) | MIT. |

### docs/00-overview

| File | Purpose |
|---|---|
| [README.md](docs/00-overview/README.md) | Folder index |
| [architecture.md](docs/00-overview/architecture.md) | Components, connections, flows, deployment shapes, reference deployment |
| [data-model.md](docs/00-overview/data-model.md) | Entities, runs and main runs, run record fields, visibility, storage layout, geometry features, indicators |
| [glossary.md](docs/00-overview/glossary.md) | Terms |
| [cloud-portability.md](docs/00-overview/cloud-portability.md) | AWS focus; translation table for Google Cloud and Azure |
| [status-and-roadmap.md](docs/00-overview/status-and-roadmap.md) | Current limits and planned work per component |

### docs/10-components

| File | Purpose |
|---|---|
| [README.md](docs/10-components/README.md) | Folder index |
| [processing-toolkit.md](docs/10-components/processing-toolkit.md) | `csdr` CLI reference, env vars, storage conventions, provenance schema, API registration, image and CI, compute profile, known issues |
| [web-app.md](docs/10-components/web-app.md) | Topology, env vars by environment, data model and route groups, machine auth, toolkit contract, data library, provenance display, deployment contract, known issues |
| [infrastructure-terraform.md](docs/10-components/infrastructure-terraform.md) | Spec of the private Terraform repo: stacks, modules, Terraform-to-Flux contract, inputs, footprint, weaknesses, tenant pattern |
| [cluster-flux-argo.md](docs/10-components/cluster-flux-argo.md) | Spec of the private Flux repo: layout, controllers, monitoring, Argo Workflows and Events, app overlays, operations, known issues |

### docs/20-deployment

| File | Purpose |
|---|---|
| [README.md](docs/20-deployment/README.md) | Folder index |
| [deployment-tiers.md](docs/20-deployment/deployment-tiers.md) | Laptop, VM, Kubernetes: comparison and choice |
| [local-development.md](docs/20-deployment/local-development.md) | App plus toolkit on one machine, registering a run |
| [single-vm.md](docs/20-deployment/single-vm.md) | App plus processing on one VM with S3 |
| [aws-eks.md](docs/20-deployment/aws-eks.md) | Full AWS build from zero: Terraform, Flux, images, DB, first workflow, teardown |
| [connecting-the-app-to-data.md](docs/20-deployment/connecting-the-app-to-data.md) | Bucket policy, CORS, URL rules, PMTiles origins, API registration, per-tier scenarios |
| [secrets-and-identity.md](docs/20-deployment/secrets-and-identity.md) | Identity and secret inventory, API key procedure, production admin bootstrap |
| [new-project-deployment.md](docs/20-deployment/new-project-deployment.md) | Derive a project deployment: repositories, configure or fork, tenant additions, release flow |
| [shared-infra-change-management.md](docs/20-deployment/shared-infra-change-management.md) | Rules for pull requests and applies on shared Terraform and Flux |

### docs/30-processing

| File | Purpose |
|---|---|
| [README.md](docs/30-processing/README.md) | Folder index |
| [running-a-workflow.md](docs/30-processing/running-a-workflow.md) | Canonical geometry, dataset, product sequence; finishing API calls; Argo mapping; troubleshooting |
| [compute-placement.md](docs/30-processing/compute-placement.md) | Cluster, VM or local decision procedure; measured evidence; recording off-cluster work |
| [workflow-templates.md](docs/30-processing/workflow-templates.md) | Argo `WorkflowTemplate` family, conventions, step tables, gotchas, improvements |
| [publishing-workflows-with-provenance.md](docs/30-processing/publishing-workflows-with-provenance.md) | Design for publishing the template beside the provenance JSON |
| [provenance-flow-today.md](docs/30-processing/provenance-flow-today.md) | Draft: how provenance is written, stored and displayed in a derived deployment today; writers, gaps, STAC links |
| [adding-a-dataset.md](docs/30-processing/adding-a-dataset.md) | Adding datasets, boundaries, products and indicators today |
| [generic-data-ingestion.md](docs/30-processing/generic-data-ingestion.md) | Interim "Add data" pathway and the planned generic ingestion workflow |

### docs/40-app-customisation

| File | Purpose |
|---|---|
| [README.md](docs/40-app-customisation/README.md) | Folder index |
| [customising-the-interface.md](docs/40-app-customisation/customising-the-interface.md) | Contract versus presentation, branding, theme, navigation, flags, migrations, versioning, publishing a fork |
| [api-and-data-contract.md](docs/40-app-customisation/api-and-data-contract.md) | The stable contract: envelope, pagination, run and output schemas, headers, IDs, visibility, health |

### docs/50-downstream

| File | Purpose |
|---|---|
| [README.md](docs/50-downstream/README.md) | Folder index |
| [building-on-the-api.md](docs/50-downstream/building-on-the-api.md) | Discovery, versions, values, caching, rate limits, browser versus server, provenance, checklist |
| [example-ocean-accounts-dashboard.md](docs/50-downstream/example-ocean-accounts-dashboard.md) | Worked example of a public downstream app and its fragilities |

### docs/60-playbooks

| File | Purpose |
|---|---|
| [README.md](docs/60-playbooks/README.md) | Folder index |
| [playbook-bootstrap-workspace.md](docs/60-playbooks/playbook-bootstrap-workspace.md) | Repositories, tools, credentials confirmed |
| [playbook-local-end-to-end.md](docs/60-playbooks/playbook-local-end-to-end.md) | Local app plus one registered run |
| [playbook-new-aws-deployment.md](docs/60-playbooks/playbook-new-aws-deployment.md) | New AWS environment end to end |
| [playbook-new-project-deployment.md](docs/60-playbooks/playbook-new-project-deployment.md) | Project instance on shared infrastructure |
| [playbook-add-dataset-and-product.md](docs/60-playbooks/playbook-add-dataset-and-product.md) | New dataset and product visible in the console |
| [playbook-infra-change.md](docs/60-playbooks/playbook-infra-change.md) | Safe change to shared Terraform or Flux |
| [playbook-downstream-app.md](docs/60-playbooks/playbook-downstream-app.md) | Downstream app reading the API correctly |

### examples/app

| File | Purpose |
|---|---|
| [README.md](examples/app/README.md) | How to use these files |
| [kubernetes-deployment.yaml](examples/app/kubernetes-deployment.yaml) | ServiceAccount, ConfigMap, migrate Job, Deployment, Service, Ingress for the single-file image |
| [docker-compose.single-vm.yml](examples/app/docker-compose.single-vm.yml) | App plus Caddy on one VM |
| [Caddyfile](examples/app/Caddyfile) | TLS and routing: `/api/*` to :4000, `/` to :3000 |
| [app.env.example](examples/app/app.env.example) | Production env template, no secrets |
| [s3-cors.json](examples/app/s3-cors.json) | Bucket CORS for app origins |
| [s3-public-read-policy.json](examples/app/s3-public-read-policy.json) | Anonymous read on a prefix |

### examples/argo

| File | Purpose |
|---|---|
| [README.md](examples/argo/README.md) | How to adapt and submit the templates |
| [dataset-template.yaml](examples/argo/dataset-template.yaml) | Dataset `WorkflowTemplate` (STAC items variant) |
| [geometry-template.yaml](examples/argo/geometry-template.yaml) | Geometry `WorkflowTemplate` (run id, cache, convert, provenance) |
| [product-wrapper-template.yaml](examples/argo/product-wrapper-template.yaml) | Product wrapper: parameters and `templateRef` to the engine |
| [products-engine-template.yaml](examples/argo/products-engine-template.yaml) | Product engine: fan-out, retry-escalated resources, consolidate, provenance |
| [catalogue-api-secret.example.yaml](examples/argo/catalogue-api-secret.example.yaml) | Shape of the `csdr-api` Secret (keys `csdr-api-hostname`, `csdr-api-key`) |
| [cronworkflow-poller.example.yaml](examples/argo/cronworkflow-poller.example.yaml) | The not-recommended per-minute poller next to a minimal poller sketch; the recommended form is `examples/flux/worker-deployment.yaml` |

### examples/flux

| File | Purpose |
|---|---|
| [README.md](examples/flux/README.md) | How to use these files |
| [repo-layout.md](examples/flux/repo-layout.md) | Recommended GitOps repository tree |
| [clusters-kustomizations.yaml](examples/flux/clusters-kustomizations.yaml) | The four Flux `Kustomization`s and their dependencies |
| [gotk-sync.example.yaml](examples/flux/gotk-sync.example.yaml) | `GitRepository` plus root `Kustomization` |
| [app-instance/kustomization.yaml](examples/flux/app-instance/kustomization.yaml), [deployment.yaml](examples/flux/app-instance/deployment.yaml), [service.yaml](examples/flux/app-instance/service.yaml), [ingress.yaml](examples/flux/app-instance/ingress.yaml) | Base manifests for one app instance |
| [app-instance-overlay/kustomization.yaml](examples/flux/app-instance-overlay/kustomization.yaml), [deployment-patch.yaml](examples/flux/app-instance-overlay/deployment-patch.yaml) | Per-environment overlay: replicas, image, hostnames, env |
| [argo-helmrelease.example.yaml](examples/flux/argo-helmrelease.example.yaml) | Argo Workflows `HelmRelease` with SSO values, persistence and archive |
| [once/create-app-db.workflow.yaml](examples/flux/once/create-app-db.workflow.yaml) | One-off database and role creation from secrets |
| [tenant-kustomizations.yaml](examples/flux/tenant-kustomizations.yaml) | Tenant chain `<tenant>-app-migrate` -> `<tenant>-app` -> `<tenant>-workers`; ownership-handover rule |
| [app-migrate-job.yaml](examples/flux/app-migrate-job.yaml) | Migrate Job named with the image digest; one release pull request changes Deployment and Job together |
| [worker-deployment.yaml](examples/flux/worker-deployment.yaml) | Recommended queue worker: Deployment poller, no IRSA, workload key from a Secret, heartbeat liveness, request budget |

### examples/terraform

| File | Purpose |
|---|---|
| [README.md](examples/terraform/README.md) | How to use these files |
| [repo-layout.md](examples/terraform/repo-layout.md) | Recommended Terraform repository tree: bootstrap, core, platform, tenants |
| [variables.example.tfvars](examples/terraform/variables.example.tfvars) | Every deployer input with placeholders |
| [secrets-manager-prereqs.md](examples/terraform/secrets-manager-prereqs.md) | Secrets that must exist before apply, names and JSON shapes |
| [modules/service_account/main.tf](examples/terraform/modules/service_account/main.tf), [variables.tf](examples/terraform/modules/service_account/variables.tf), [outputs.tf](examples/terraform/modules/service_account/outputs.tf) | Generic IRSA-to-S3 module |
| [modules/github_oidc_ecr/main.tf](examples/terraform/modules/github_oidc_ecr/main.tf), [variables.tf](examples/terraform/modules/github_oidc_ecr/variables.tf), [outputs.tf](examples/terraform/modules/github_oidc_ecr/outputs.tf) | ECR repository plus GitHub OIDC publisher role |

### examples/provenance

| File | Purpose |
|---|---|
| [README.md](examples/provenance/README.md) | Field by field explanation; file form versus database form |
| [dataset-run.provenance.example.json](examples/provenance/dataset-run.provenance.example.json) | Real-shaped dataset run provenance from the reference deployment |
| [product-run.provenance.example.json](examples/provenance/product-run.provenance.example.json) | Real-shaped product run provenance |

### examples/downstream

| File | Purpose |
|---|---|
| [README.md](examples/downstream/README.md) | How to run the clients |
| [sdf_client.py](examples/downstream/sdf_client.py) | Dependency-free Python client with pagination, main-run resolution, filtered export, retry |
| [sdf-fetch.mjs](examples/downstream/sdf-fetch.mjs) | Node equivalent |
| [openapi-reference-0.3.3.json](examples/downstream/openapi-reference-0.3.3.json) | Snapshot of the reference deployment's OpenAPI document; prefer the live `/api/v0/doc` |

## Keeping this index true

Every file under `docs/` and `examples/` must appear above. When you add or rename one, update this
file in the same change. When a checked fact drifts, update the document, `status-and-roadmap.md`
and this file together.
