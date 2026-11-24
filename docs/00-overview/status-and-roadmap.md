# Status and roadmap

**Purpose.** Record where each component is today and what is planned, so agents do not build on
assumptions that are about to change.
**Read this when** you are deciding whether to extend something or wait for the planned version.

Checked 2026-11 against `csdr-cloud-spatial@f6cda09` and `csdr-cloud-spatial-app@580f2c2` (v0.3.3).

## Processing toolkit

**Status.** Works end to end for the dataset types it was written for: STAC API collections,
static STAC items, zipped GeoTIFF archives, zipped vector archives and remotely partitioned
GeoParquet. Products support raster (STAC-GeoParquet plus COGs, Dask) and two vector layouts.
Provenance capture is mature: every step records its command, inputs, outputs, source function and
the image that ran it. Local and containerised execution both work; the image is the unit of
deployment.

**Limits today.** One CLI module per source; a hard-coded indicator allow-list; vector products
hard-wired to two layouts; no custom S3 endpoint; several correctness bugs listed in
[processing-toolkit.md](../10-components/processing-toolkit.md#13-known-issues-checked-2026-11-csdr-cloud-spatialf6cda09).

**Planned.** A generic data processing workflow so that any source can be ingested without new code:
upload of different formats, connection to online APIs, static downloads and STAC sources, with the
same provenance. The seeds are already there: `csdr stac index` is dataset-agnostic, `csdr ace
index` is being generalised, and `csdr convert` is the generic conversion group. As this lands,
the Argo templates become a single compact template parameterised by source type. See
[generic-data-ingestion.md](../30-processing/generic-data-ingestion.md).

## Web app and API

**Status.** Mature. Can be used as is, or as the starting point for a customised interface. Full
REST API with OpenAPI, API keys, organisations, visibility, reports with PDF publishing, dashboards,
charts, boundary vector tiles, data library search. Single-file container image published on
version tags.

**Limits today.** Provenance JSON is stored but not displayed; product summaries are not refreshed
automatically; the toolkit does not set main runs; `PMTILES_ALLOWED_ORIGINS` defaults to rejecting
everything; rate limiters are per replica. See [web-app.md](../10-components/web-app.md#11-known-issues-checked-2026-11-csdr-cloud-spatial-app580f2c2).

**Planned.** Upstreaming of the generic ingestion pathway (data submissions, source requests,
reviewed imports) that a derived project built; a brand/profile configuration object so forks do
not hard-code branding checks; display of provenance and of the workflow template that produced a
run. See [publishing-workflows-with-provenance.md](../30-processing/publishing-workflows-with-provenance.md).

## Infrastructure (Terraform, private)

**Status.** Deploys one AWS account with one EKS cluster, Karpenter, RDS, buckets, ECR, IRSA, DNS,
certificates, SES and Cognito, and layers a production instance and project instances onto the
same cluster. Applied manually from operator machines.

**Limits today.** Monolithic services state; the README lags the layout; static keys for the Argo
artifact bucket and SMTP; per-object-version IAM grants that caused heavy pull-request churn; an
idle legacy AWS Batch stack. See [infrastructure-terraform.md](../10-components/infrastructure-terraform.md).

**Planned.** A tenant module so a project deployment is one map entry; a private overlay repo
consuming public modules; automated plan and apply with per-stack scoping.

## GitOps (Flux, private)

**Status.** Flux reconciles controllers, configs, apps and workflows from one deploy branch. Argo
Workflows runs 45 public `WorkflowTemplate`s (datasets, geometries, product wrappers, product
engines). Monitoring with Prometheus, Loki, Grafana.

**Limits today.** Event-driven triggers are scaffolding; all real runs are manual or cron.
Per-minute polling cron workflows from a derived project produced thousands of empty pods a day.
Product fan-out is one pod per boundary per year, most doing under 30 seconds of work. Workflow
archive is not enabled. Some objects on the cluster are not in git. See
[cluster-flux-argo.md](../10-components/cluster-flux-argo.md) and
[compute-placement.md](../30-processing/compute-placement.md).

**Planned.** Compact generic ingestion template; batched product fan-out; publishing the workflow
template beside the provenance so templates are public without the Flux repo being public.

## This guide

**Status.** First complete version. Everything is checked against the repositories and the live
reference deployment at the date above.

**Keep current.** When a limit above is removed, update the component document, this page, and
`AGENTS.md` in the same pull request.

## Related

- [architecture.md](architecture.md)
- [../10-components/README.md](../10-components/README.md)
