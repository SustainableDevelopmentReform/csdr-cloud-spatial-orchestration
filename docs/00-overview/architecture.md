# Architecture

**Purpose.** Explain what the CSDR Cloud Spatial framework is made of, how the parts connect, and
where data and control flow.
**Read this when** you are new to the framework, or before you change how any two components talk
to each other.

## The one-paragraph version

The framework turns source geospatial data (rasters, vectors, STAC catalogues) into **indicator
values per boundary per time point**, with provenance, and serves them through a web console and a
REST API. A Python toolkit does the processing and writes files plus a provenance JSON to object
storage. A web application stores the catalogue (datasets, boundaries, products, indicators), the
**runs** that produced each version, and the resulting values in PostGIS, and serves them to people
and to downstream applications. The toolkit registers each run with the app through the API. The
processing can run on a laptop, on a single virtual machine, or as Argo Workflows on a Kubernetes
cluster; the app does not care where, as long as the data files are reachable over HTTPS and the run
is registered.

## Components

| Component | Repository | Visibility | What it does |
|---|---|---|---|
| Processing toolkit | `csdr-cloud-spatial` | public | `csdr` CLI and Docker image. Caches sources, converts to cloud-native formats (STAC-GeoParquet, GeoParquet, COG, PMTiles), computes indicators per boundary with Dask, writes provenance, registers runs via the API. |
| Web app and API | `csdr-cloud-spatial-app` | public | Next.js console plus Hono REST API (`/api/v0`), PostGIS data model, Better Auth with API keys, reports, dashboards, charts, boundary vector tiles. |
| Infrastructure as code | `csdr-cloud-spatial-terraform` | private | AWS account resources: VPC, EKS, Karpenter, RDS Postgres, S3 buckets, ECR, IRSA roles, GitHub OIDC roles, DNS and certificates, SES, Cognito SSO for operator tools. |
| GitOps | `csdr-cloud-spatial-flux` | private | Flux manifests for the cluster: Argo Workflows and Events, cert-manager, ingress-nginx, monitoring, the app Deployments, and the Argo `WorkflowTemplate`s that run the toolkit. |
| Downstream applications | e.g. `goap-oceaneez-accounts` | public | Independent apps that read the API of a deployment. |

The infrastructure and GitOps repositories are private because they hold environment-specific
identifiers. This guide specifies them well enough to rebuild. See
[infrastructure-terraform.md](../10-components/infrastructure-terraform.md) and
[cluster-flux-argo.md](../10-components/cluster-flux-argo.md).

## How the parts connect

```mermaid
flowchart LR
  subgraph Sources
    SRC[Source data<br/>STAC APIs, zipped rasters,<br/>partitioned parquet, shapefiles]
  end

  subgraph Processing["Processing (laptop, VM, or Argo on Kubernetes)"]
    CLI[csdr CLI<br/>container image]
  end

  subgraph Storage["Object storage (S3)"]
    DATA[(Data files<br/>GeoParquet, STAC-GeoParquet,<br/>COG, PMTiles)]
    PROV[(provenance.json<br/>next to each data file)]
  end

  subgraph App["Web app (one container: web :3000, API :4000)"]
    API[REST API /api/v0]
    DB[(PostGIS<br/>catalogue, runs, outputs)]
    WEB[Console UI]
  end

  BROWSER[Browser]
  DOWN[Downstream apps]

  SRC --> CLI
  CLI -->|writes| DATA
  CLI -->|writes| PROV
  CLI -->|POST runs and outputs<br/>x-api-key| API
  API <--> DB
  WEB --> API
  BROWSER --> WEB
  BROWSER -->|fetches files directly<br/>HTTPS, CORS| DATA
  DOWN -->|GET /api/v0/...| API
```

Three facts about this picture drive most of the operational rules in this guide:

1. **The API stores URLs, not bytes.** A run record holds `dataUrl`, `dataPmtilesUrl` and
   `provenanceUrl`. The browser fetches those files itself. So the bucket must allow anonymous
   read and CORS for the app's origin, and `s3://` URLs are rewritten client-side to the AWS global
   endpoint. See [connecting-the-app-to-data.md](../20-deployment/connecting-the-app-to-data.md).
2. **The toolkit only creates runs and outputs.** Datasets, boundaries, products and indicators are
   created first, in the app, and their IDs are passed to the CLI. After the toolkit registers a run,
   someone or something must still set it as the main run and refresh the product summary.
   See [running-a-workflow.md](../30-processing/running-a-workflow.md).
3. **Provenance is self-describing.** Every run carries the container image tag, the code commit URL
   and the ordered list of CLI steps that produced it. That is what makes it legitimate to run small
   steps off-cluster: the record is the same. See
   [compute-placement.md](../30-processing/compute-placement.md).

## The processing flow for one product

```mermaid
sequenceDiagram
  participant Op as Operator or agent
  participant App as App API
  participant W as Workflow (CLI steps)
  participant S3 as Object storage

  Op->>App: create dataset, geometries, product, indicators (UI or POST)
  Op->>W: start geometry workflow (ids, URLs, version)
  W->>S3: cache zip, convert to GeoParquet + PMTiles
  W->>S3: write <file>.parquet.provenance.json
  W->>App: POST /geometries-run, POST /geometry-output/bulk
  Op->>W: start dataset workflow
  W->>S3: index STAC items or extract COGs, write STAC-GeoParquet
  W->>App: POST /dataset-run (returns run id)
  Op->>W: start product workflow (dataset run id, geometries run id)
  W->>S3: process-geometry per boundary and year, consolidate parquet
  W->>App: POST /product-run, POST /product-output/bulk per indicator and time
  Op->>App: set-as-main-run, refresh-summary, set visibility
  App-->>Op: product visible in console and API
```

## Deployment shapes

The same three components run in three shapes. The data model and the API are identical in all of
them; only where processes run and how they reach storage changes.

| Shape | App | Processing | Storage | When |
|---|---|---|---|---|
| Laptop | `docker compose` (PostGIS, Mailpit, SeaweedFS) plus `pnpm dev` | `csdr` in a venv | local disk, or a real S3 bucket | development, testing a dataset, small one-off analyses |
| Single VM | single-file image behind Caddy or nginx | `csdr` in a venv or container, cron or a long-running worker | S3 bucket with public prefix | a small team, modest data volumes, lowest operational burden |
| Kubernetes (EKS) | Deployment per instance behind ingress-nginx | Argo Workflows on Karpenter spot nodes | S3 with IRSA | large fan-out compute, several app instances, shared platform |

See [deployment-tiers.md](../20-deployment/deployment-tiers.md) for how to choose.

## Where the reference deployment runs

The reference public deployment runs the Kubernetes shape on AWS in one account: one EKS cluster,
one RDS Postgres instance shared by several app instances (a development instance at
`https://data.dev.sd17.org`, a production instance, and project instances), one public-read data
bucket, and Argo Workflows for processing. There is no separate processing VM in the reference
deployment today (checked 2026-11). Small operational steps, when they happen, run as Argo pods or
from an operator's machine. This guide treats the VM tier as a first-class option because it is the
right answer for many deployments, and because the provenance model does not distinguish between
tiers.

## Related

- [data-model.md](data-model.md)
- [status-and-roadmap.md](status-and-roadmap.md)
- [cloud-portability.md](cloud-portability.md)
- [../10-components/README.md](../10-components/README.md)
