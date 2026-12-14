# Generic data ingestion

**Purpose.** Describe the interim pathway for adding data through the app that a derived project
built, the boundaries that made it safe, and the planned generic ingestion workflow that will
replace per-source code.
**Read this when** a deployment needs users to contribute data, or you are deciding whether to
write a new dataset module or wait.

## Today: one module per source

The public toolkit ingests a source by having a CLI module for it (`cli_dataset_<name>.py`,
`cli_geometry_<name>.py`) and an Argo template per dataset, geometry and product. STAC sources are
already generic (`csdr stac index` for static items, `csdr ace index` for API collections), zipped
vector boundaries are generic (`csdr convert zip-to-parquet`), and everything else is bespoke. See
[adding-a-dataset.md](adding-a-dataset.md). Two generic conversion commands that need no per-source
module are proposed in open pull requests: `csdr convert vector-to-geoparquet` for any single vector
file (csdr-cloud-spatial PR #171, checked 2026-11-26 at `5f06c59`) and `csdr convert raster-to-stac`
for a single-band GeoTIFF (PR #172, checked 2026-11-26 at `c647c38`); see
[processing-toolkit.md section 14](../10-components/processing-toolkit.md#14-proposed-changes-in-open-pull-requests-checked-2026-11-26).

## The interim pathway: "Add data" in the console

A derived project needed users to contribute data without a developer writing a module each time.
It added an "Add data" area to its fork of the app with three entry points. The design is described
here generically because it is the template for the planned upstream feature.

```mermaid
flowchart LR
  U[Contributor] -->|1 upload CSV of values<br/>or describe an online source| APP[App API + web pod]
  APP -->|receipt row + original bytes<br/>to private bucket| DB[(App DB)]
  R[Workspace admin] -->|2 review: accept, decline,<br/>needs information| APP
  APP -->|3 queue an immutable,<br/>bounded selection| DB
  W[Toolkit worker<br/>scoped workload key,<br/>no cloud credentials] -->|4 claim one item| APP
  W -->|fetch from allow-listed provider,<br/>write snapshot + GeoParquet index + manifest| W
  W -->|5 upload artefacts through the API| APP
  R -->|6 accept| APP
  APP -->|7 create dataset + run<br/>or product + run + outputs<br/>with provenance, in one transaction| DB
```

### Entry points

1. **Use existing data.** A link to the data library, to discourage duplicates.
2. **Upload measurements.** A small CSV (about 2 MB, 10,000 rows) of precomputed values with
   columns for boundary ID, time point, indicator ID and value, plus source URL, custodian,
   licence, methodology, caveats, an evidence class and a rights confirmation. Every row must
   reference an existing boundary version and measured indicator. On acceptance the app creates a
   dataset, dataset run, product, product run and product outputs in one transaction, sets main
   runs, and attaches provenance stating that values were imported without recomputation. **This
   path never touches the cluster.**
3. **Connect an online service.** A form describing a source (service type such as STAC, OGC,
   ArcGIS, OData, CKAN or file download; what it provides; access; refresh). An admin reviews it.
   For service types with an executable connector, the admin queues an immutable bounded selection.
   A toolkit worker claims it, fetches metadata within hard bounds (items, pages, bytes, time),
   writes a snapshot, a GeoParquet index and a manifest, and uploads them through the API. The admin
   accepts, and the app creates an ordinary dataset run whose `workflowDag` records the exact
   toolkit command, source function and hashes.

Variants built on the same machinery: boundary preparation (select features from an external
catalogue and register them as an ordinary geometries run) and calculations (run an approved
product method over a chosen dataset run and boundary, producing an ordinary product run and a draft
report).

### Boundaries that made it safe

- **Receipts are operational, not analytical.** No new object type was added to the data model.
  Everything a user contributes ends up as ordinary dataset/run or product/run/output records with
  `provenanceJson`, `workflowDag` and `workflowDagSimple`, so the existing lineage views render it.
- **The app database is the queue.** A status column, a lease, a claim bound to a key, explicit
  admin retry. No message broker, no push to the workflow engine.
- **Workers are untrusted.** They have no cloud credentials, upload only through the API, use an
  allow-list per connector, and a human acceptance step remains because a compromised worker could
  submit a misleading result within an approved selection.
- **Every capability behind a default-off flag**, each queue independently suspendable.
- **Provenance records limitations honestly**: "metadata only, rasters not downloaded or clipped,
  pagination is not a snapshot".

### What to do differently

The one operational mistake was running the workers as per-minute `CronWorkflow`s. They produced
thousands of empty pods a day. Run them as a long-lived poller instead; see
[compute-placement.md](compute-placement.md).

## Planned: a generic data ingestion workflow

The current development cycle is building a generic ingestion workflow in the public toolkit and
app so that any source can be ingested without new code. The intent, as stated by the maintainers:

- **Upload of different formats**: GeoTIFF, GeoPackage, Shapefile, GeoParquet, CSV with
  geometry or boundary references, zipped archives.
- **Connection to online APIs**: OGC API Features, ArcGIS Feature Services, generic REST with a
  mapping.
- **Static downloads**: HTTP(S) URLs to files or archives, cached under `raw/` as today.
- **STAC sources**: static items and API collections, already supported by `csdr stac index` and
  `csdr ace index`, unified.

The output of ingestion stays what it is today: a STAC-GeoParquet or GeoParquet index under
`datasets/<slug>/<version>/`, a provenance JSON beside it, and a dataset run in the catalogue. The
Argo side becomes one compact `WorkflowTemplate` parameterised by source type instead of one per
dataset. The interim pathway's receipts, review and worker pattern are the candidates for upstreaming
as the app side of this.

Until that lands: use `stac index` or `ace index` for anything STAC, `convert zip-to-parquet` for
zipped boundaries, and write a module only for genuinely new source shapes. Keep new modules thin
and generic (parameters, not constants) so they fold into the generic workflow.

## Related

- [adding-a-dataset.md](adding-a-dataset.md)
- [compute-placement.md](compute-placement.md)
- [../00-overview/status-and-roadmap.md](../00-overview/status-and-roadmap.md)
- [../20-deployment/new-project-deployment.md](../20-deployment/new-project-deployment.md)
- [../40-app-customisation/customising-the-interface.md](../40-app-customisation/customising-the-interface.md)
