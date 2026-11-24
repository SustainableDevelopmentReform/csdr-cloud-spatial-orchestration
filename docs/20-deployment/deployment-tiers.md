# Deployment tiers

**Purpose.** Describe the three shapes a deployment can take, what each needs, and how to choose.
**Read this when** you are starting a new deployment, or deciding whether a given processing job
belongs on a laptop, a VM or the cluster.

## The tiers

| | Laptop | Single VM | Kubernetes (EKS) |
|---|---|---|---|
| **App** | `docker compose` for PostGIS, Mailpit, SeaweedFS; `pnpm dev` or the single-file image | Single-file image behind Caddy or nginx on one host; managed Postgres or local PostGIS | One Deployment per instance behind ingress-nginx; RDS Postgres shared by instances |
| **Processing** | `csdr` in a virtual environment or in the toolkit container | `csdr` in a venv or container; cron, systemd timers, or a long-running worker | Argo `WorkflowTemplate`s on Karpenter spot nodes |
| **Storage** | Local disk under `./cache`, or a real S3 bucket | S3 bucket with a public-read prefix and CORS | S3 bucket, IRSA for pods |
| **Identity** | Your AWS profile; an API key from the local app | Instance role for S3; API key in an env file | IRSA for pods; GitHub OIDC for CI; API key in a Kubernetes Secret |
| **Who runs it** | One developer | A small team | A platform team, or an agent following [aws-eks.md](aws-eks.md) |
| **Fits** | Development, tests, one-off analyses, small datasets, authoring a new dataset module | Production for modest volumes; a project with a few datasets and boundaries; anything where the fan-out is tens, not thousands, of tasks | Thousands of per-boundary tasks, several app instances, GPU bursts, shared platform for several projects |
| **Monthly cost** | None beyond S3 | One VM plus S3 plus Postgres | Order of hundreds of US dollars baseline before compute bursts |
| **Operational burden** | Low | Low to medium | High: Terraform, Flux, Argo, Karpenter, monitoring |

The data model, the API and the provenance record are identical in all three. A run registered
from a laptop is indistinguishable in the catalogue from one registered by Argo, provided it was
produced by the same image or an equivalent code commit and the provenance step ran. That is
deliberate. See [../30-processing/compute-placement.md](../30-processing/compute-placement.md).

## Choosing

Answer these in order.

1. **Is this for development or a test?** Laptop. Stop here.
2. **Does the heaviest product you expect need more than a few hundred `process-geometry` tasks,
   or more memory than one large VM provides?** The GMW-by-EEZ product in the reference
   deployment is about 300 boundaries by up to 11 years. If yes, Kubernetes. If you are unsure,
   start on a VM and measure; the toolkit and provenance do not change when you move.
3. **Do you need several app instances with different branding, data or access, on shared
   infrastructure?** Kubernetes, with the tenant pattern in
   [new-project-deployment.md](new-project-deployment.md).
4. **Otherwise** a single VM is the right answer. It is cheaper, simpler and easier for an agent to
   operate correctly.

## What the reference deployment does

The reference deployment is the Kubernetes tier: one EKS cluster, one RDS instance, one public data
bucket, Argo Workflows for all processing, and several app instances (development, production,
project). There is no processing VM in it today (checked 2026-11). The guide still documents the VM
tier fully, because the analysis in
[compute-placement.md](../30-processing/compute-placement.md) shows that a large share of the
jobs sent to the cluster did not need it.

## Mixing tiers

Mixing is normal and supported:

- Process a new dataset locally at coarse resolution to validate it, then run the full product on
  the cluster. Same CLI, same provenance step; only `--target-location` and the image change.
- Run the app on the cluster and do small registration or metadata steps from an operator machine
  or a VM, posting to the cluster app's API. The run record is the same shape.
- Run a long-lived poller for queued work as a small Deployment or on a VM, and reserve Argo for
  fan-out compute.

Rules when mixing: always point `CSDR_API_HOSTNAME` at the instance that owns the catalogue
entries; always write to a bucket the app's browser clients can read; always set `IMAGE_REPO` and
`IMAGE_TAG` so provenance states what code ran; never register a run from a code tree that is not
pushed to the repository the provenance links to.

## Related

- [local-development.md](local-development.md)
- [single-vm.md](single-vm.md)
- [aws-eks.md](aws-eks.md)
- [connecting-the-app-to-data.md](connecting-the-app-to-data.md)
- [../30-processing/compute-placement.md](../30-processing/compute-placement.md)
