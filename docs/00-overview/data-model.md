# Data model

**Purpose.** Define the entities the whole framework shares: datasets, geometries, products,
indicators, runs, outputs, main runs, visibility, provenance, and the storage layout that mirrors
them.
**Read this when** you need to name things correctly, decide where a file goes, or understand what a
run record contains.

## Entities

```mermaid
erDiagram
  DATASET ||--o{ DATASET_RUN : "has versions"
  GEOMETRIES ||--o{ GEOMETRIES_RUN : "has versions"
  PRODUCT ||--o{ PRODUCT_RUN : "has versions"
  DATASET ||--o{ PRODUCT : "feeds"
  GEOMETRIES ||--o{ PRODUCT : "segments"
  GEOMETRIES_RUN ||--o{ GEOMETRY_OUTPUT : "one per feature"
  PRODUCT_RUN }o--|| DATASET_RUN : "built from"
  PRODUCT_RUN }o--|| GEOMETRIES_RUN : "built from"
  PRODUCT_RUN ||--o{ PRODUCT_OUTPUT : "value per indicator, time, feature"
  PRODUCT_OUTPUT }o--|| GEOMETRY_OUTPUT : "for"
  PRODUCT_OUTPUT }o--|| INDICATOR : "measures"
  INDICATOR_CATEGORY ||--o{ INDICATOR : "groups"
```

| Entity | API path | Meaning | Who creates it |
|---|---|---|---|
| **Dataset** | `/api/v0/dataset` | Source data to analyse, e.g. a global mangrove extent map. | A person in the console, or a client via `POST` |
| **Geometries** (boundaries) | `/api/v0/geometries` | A set of polygons used to segment data, e.g. Exclusive Economic Zones. The console calls these *boundaries*. | Same |
| **Product** | `/api/v0/product` | One dataset combined with one geometries set, e.g. "mangroves per EEZ". | Same |
| **Indicator** | `/api/v0/indicator` | A measured variable computed for a product, e.g. `sum-mangrove-area` in m². *Derived* indicators are expressions over measured ones. | Same. The ID must equal the key the toolkit uses. |
| **Indicator category** | `/api/v0/indicator-category` | Grouping for indicators. | Same |
| **Run** (dataset, geometries, product) | `/api/v0/{dataset,geometries,product}-run` | One execution that produced one version of the entity's data, with provenance. | The toolkit, via the API |
| **Geometry output** | `/api/v0/geometry-output` | One feature of a geometries run (a polygon with properties). | The toolkit, in bulk |
| **Product output** | `/api/v0/product-output` | One value: product run x indicator x time point x geometry output. | The toolkit, in bulk |
| **Report, Dashboard** | `/api/v0/report`, `/api/v0/dashboard` | Authored content built on product outputs. | People in the console |
| **Organization** | `/api/v0/organization` | Workspace boundary for access control. | Admins |

Proposed (csdr-cloud-spatial PRs #172 and #173, checked 2026-11-26 at `c647c38` and `b1ce337`):
each product output posted by `csdr provenance product` may carry its row's method `metadata`.
Zonal statistics put their cell rule, cell counts and percentile method there; `vector-aggregate`
puts its counting rule, area CRS and per-measure definitions there. The run-level keys every row
carries (`command`, `geometryProvenanceUrl`, `datasetProvenanceUrl`) are left out because the
product run's provenance already holds them, and `metadata` is omitted when nothing else remains,
so existing products post exactly the body they post today. The app's
`POST /api/v0/product-output/bulk` already accepts an optional, nullable `metadata` per output
([OpenAPI snapshot](../../examples/downstream/openapi-reference-0.3.3.json)), and stores it in the
`metadata` column of `product_output` (checked 2026-11, `csdr-cloud-spatial-app@580f2c2`).

## Runs and versions

Every dataset, geometries set and product has a `mainRunId`. It points at the run that is the
**current version**. A run's status is derived: `latest` if it is the main run, `previous` if it is
older than the main run, `draft` if there is no main run yet or the run is newer than the main run.

Rules that follow:

- A main run cannot be deleted.
- The data library's spatial filter, product summaries and public visibility all go through the
  main run. A product with no main run, or a main run with no summary, cannot be made public.
- Downstream consumers should treat the entity ID as the stable identity and the main run as the
  version, and record the run IDs they actually read.
- The toolkit never sets the main run or refreshes the summary. Those are separate API calls
  (`POST .../set-as-main-run`, `POST /api/v0/product-run/{id}/refresh-summary`) or console actions.

Run identifiers differ by kind (checked 2026-11):

| Kind | Run ID | Storage path |
|---|---|---|
| Dataset run | Assigned by the database on `POST`. Not written back to the file. | No run ID in the path: `datasets/<slug>/<version>/...` |
| Geometries run | Supplied by the caller (`--run-id`, from `csdr helpers create-run-id`) and used as the DB key. | `geometries/<slug>/<version>/runs/<run-id>/...` |
| Product run | Supplied by the caller the same way. | `products/<slug>/<version>/runs/<run-id>/...` |

## Run record fields

All three run tables share these columns. They are also what the toolkit posts.

| Field | Meaning |
|---|---|
| `id`, `name`, `description`, `metadata` | Identity and free text. `metadata` is unstructured JSON, not rendered. |
| `imageCode` | URL of the code tree that produced the run, e.g. `https://github.com/<org>/csdr-cloud-spatial/tree/<commit>/` |
| `imageTag` | Container image reference that produced the run |
| `dataUrl`, `dataType`, `dataSize`, `dataEtag` | The primary data file, its format (`stac-geoparquet`, `geoparquet`, `parquet`, `zarr`), size and ETag |
| `dataPmtilesUrl` | Optional PMTiles for map display (dataset and geometries runs) |
| `provenanceUrl` | URL of the `*.provenance.json` next to the data |
| `provenanceJson` | The full provenance document, stored verbatim |
| `workflowDag` | Ordered list of steps: label, command, inputs, outputs, source file and function, completion time |
| `workflowDagSimple` | A short human summary: description, inputs, methods, outputs |
| `bounds` (dataset run) | Bounding polygon used by the data library filter |
| `datasetRunId`, `geometriesRunId` (product run) | The exact inputs the product was built from |
| `mapConfig` (product run) | Display configuration |

The console's **Lineage** tab renders `workflowDag` and `workflowDagSimple`. `provenanceJson` and
`provenanceUrl` are stored but not currently displayed (checked 2026-11,
`csdr-cloud-spatial-app@580f2c2`). See
[publishing-workflows-with-provenance.md](../30-processing/publishing-workflows-with-provenance.md).

## Visibility and access

Top-level entities carry `visibility` of `private`, `public` or `global`, an `organizationId` and a
creator. Runs and outputs inherit from their parent. Anonymous users can read `public` and `global`
resources only when the deployment sets `ACCESS_CONTROL_ALLOW_ANONYMOUS_PUBLIC=true`, which is off
by default in production. Writes require an organisation admin role, and in production the writing
user must have two-factor authentication enabled, even when the write arrives with an API key. See
[secrets-and-identity.md](../20-deployment/secrets-and-identity.md).

## Storage layout

Processing writes to one bucket (or local directory) using this convention. Versions are dashed
semver strings such as `0-0-1`. The convention is enforced by the workflow arguments, not by code.

```text
<data-bucket>/
  datasets/<dataset-slug>/<version>/
    raw/<source files>                     cached sources (no run id)
    data/<extracted COGs, STAC items>      for zipped raster sources
    <index>.parquet                        STAC-GeoParquet or GeoParquet index (the dataUrl)
    <index>.parquet.provenance.json
    <index>.pmtiles                        optional
  geometries/<geometries-slug>/<version>/
    raw/<source zip>
    runs/<run-id>/<layer>.parquet          GeoParquet with csdr-id and csdr-name columns
    runs/<run-id>/<layer>.pmtiles
    runs/<run-id>/<layer>.parquet.provenance.json
  products/<product-slug>/<version>/
    runs/<run-id>/<indicator-path>/<datetime>/<product-id>-<geometry-id>.json   per boundary and time
    runs/<run-id>/<indicator-path>/<product-id>.parquet                         consolidated (the dataUrl)
    runs/<run-id>/<indicator-path>/<product-id>.parquet.provenance.json
```

Local runs use `./cache/` with the same sub-structure. The reference deployment's public bucket is
named in the public toolkit's `Makefile`.

## Geometry features

`csdr convert zip-to-parquet` adds two columns to every feature: `csdr-name` (from `--name-field`,
must be non-empty, should be unique) and `csdr-id` (a UUID). `csdr-id` becomes
`geometry_output.id` and is the join key for every product output. Known issue: `csdr-id` is seeded
from the current time, so each conversion mints new IDs; product runs are therefore tied to one
geometries run, and downstream bookmarks on geometry output IDs break when the boundaries are
re-run (checked 2026-11, `csdr-cloud-spatial@f6cda09`).

## Indicators as the toolkit computes them

The toolkit has a hard-coded allow-list of indicator keys (`KNOWN_INDICATORS` in
`csdr-cloud-spatial/csdr/cli_products.py`) in three families: `sum-<x>-area` (m² in an equal-area
projection), `count-<x>` (feature counts) and `percent-<x>-area` (share of boundary area). The
indicator must exist in the app with the same ID before the product provenance step posts outputs.
Loading indicators from the database instead of the allow-list is a stated TODO.

## Related

- [architecture.md](architecture.md)
- [glossary.md](glossary.md)
- [../10-components/processing-toolkit.md](../10-components/processing-toolkit.md)
- [../10-components/web-app.md](../10-components/web-app.md)
- [../40-app-customisation/api-and-data-contract.md](../40-app-customisation/api-and-data-contract.md)
