# Status and roadmap

**Purpose.** Record where each component is today and what is planned, so agents do not build on
assumptions that are about to change.
**Read this when** you are deciding whether to extend something or wait for the planned version.

Checked 2026-11 against `csdr-cloud-spatial@f6cda09` and `csdr-cloud-spatial-app@580f2c2` (v0.3.3).
Infrastructure and GitOps statements marked "checked 2026-11-24" were re-checked read-only against
the private repositories and the cluster after a derived project's deployment uplift.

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

**Proposed (open pull requests, checked 2026-11-26).** None is merged; `main` is still `f6cda09`.
Details in [processing-toolkit.md section 14](../10-components/processing-toolkit.md#14-proposed-changes-in-open-pull-requests-checked-2026-11-26).

- [#169](https://github.com/SustainableDevelopmentReform/csdr-cloud-spatial/pull/169) at `492b187`: case-preserving storage URLs, API timeouts with redirects
  refused, an optional organisation header with a membership check, `CSDR_PROVENANCE_STEPS_DIR`,
  and `--workflow-template-*` provenance options.
- [#171](https://github.com/SustainableDevelopmentReform/csdr-cloud-spatial/pull/171) at `5f06c59`: `csdr convert vector-to-geoparquet` (and `zip-to-parquet` for
  GeoPackage and GeoJSON members), an indicator registry that accepts any id matching a family,
  batched fan-out (`--batch-size`, `--geometry-ids`) and provenance passthrough
  (`--source-sha256`, `--source-version-id`, `--provenance-extra`).
- [#172](https://github.com/SustainableDevelopmentReform/csdr-cloud-spatial/pull/172) at `c647c38`: `csdr convert raster-to-stac`, zonal statistics families, an
  explicit raster cell rule, nodata never counted as area, and each product output's method
  `metadata` posted to the app.
- [#173](https://github.com/SustainableDevelopmentReform/csdr-cloud-spatial/pull/173) at `b1ce337`: `csdr products vector-aggregate` with declared counting rules,
  prepared values (`prepare-precomputed`, `bind-regions`), a read-only catalogue reader and private
  Parquet staging for the new engine.

The design conversation, including the measurement changes left for a maintainers' decision, is
issue [#170](https://github.com/SustainableDevelopmentReform/csdr-cloud-spatial/issues/170).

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

**Limits today.** Monolithic services state; static keys for the Argo artifact bucket and SMTP; an
idle legacy AWS Batch stack. See [infrastructure-terraform.md](../10-components/infrastructure-terraform.md).

**Resolved (checked 2026-11-24).** Karpenter nodes now get the configured root disk (the block
device mapping named the wrong root device; new nodes report about 110 GB allocatable ephemeral
storage instead of about 16 GB). The derived project's resources moved into a `modules/tenant`
instance driven by a `tenants` map, as an in-state refactor with `moved` blocks and no resource
changes from the moves. Its CI roles use a generic `github_oidc_role` module with exact subjects
and prefix grants instead of per-object-version IAM pins. ECR repositories have lifecycle policies
whose first rule protects release tags. The README was rewritten.

**Planned.** Splitting the tenant into its own state; a private overlay repo consuming public
modules; automated plan and apply with per-stack scoping. See
[infrastructure-terraform.md section 10.3](../10-components/infrastructure-terraform.md#103-recommended-design).

## GitOps (Flux, private)

**Status.** Flux reconciles controllers, configs, apps and workflows from one deploy branch. Argo
Workflows runs 45 public `WorkflowTemplate`s (datasets, geometries, product wrappers, product
engines). Monitoring with Prometheus, Loki, Grafana.

**Limits today.** Event-driven triggers are scaffolding; all real runs are manual, cron or a
long-running queue poller. Product fan-out is one pod per boundary per year, most doing under 30
seconds of work. Public templates default to `:latest`. See
[cluster-flux-argo.md](../10-components/cluster-flux-argo.md) and
[compute-placement.md](../30-processing/compute-placement.md).

**Resolved (checked 2026-11-24).** The derived project's per-minute polling `CronWorkflow`s, which
produced thousands of empty pods a day, were replaced by long-running Deployment pollers in a tenant
namespace ([worker-deployment.yaml](../../examples/flux/worker-deployment.yaml)); one queue still
waits on a worker change and runs every 5 minutes meanwhile. The tenant has its own Flux
Kustomization chain (migrate Job, app, workers) and a hardened app Deployment (2 replicas, surge 1
and unavailable 0, probes, PodDisruptionBudget, preferred anti-affinity). The Argo workflow archive
is on, a Flux `Alert` sends reconciliation errors, and the cluster-only templates and stale sources
were deleted.

**Planned.** Compact generic ingestion template; batched product fan-out; publishing the workflow
template beside the provenance so templates are public without the Flux repo being public.

## This guide

**Status.** First complete version. Everything is checked against the repositories and the live
reference deployment at the date above. Updated 2026-11-24 with the lessons of a derived project's
deployment uplift: worker Deployments, tenant Kustomizations, digest-named migrate Jobs, the Flux
manifest-check contract, the Terraform in-state tenant refactor, OIDC role shape, ECR lifecycle
rules and workload-key expiry. Updated 2026-11-26 with the open toolkit pull requests #169 and #171
to #173, described as proposed wherever a reader would look; facts about `f6cda09` are unchanged.

**Keep current.** When a limit above is removed, update the component document, this page, and
`AGENTS.md` in the same pull request.

## Related

- [architecture.md](architecture.md)
- [../10-components/README.md](../10-components/README.md)
