# Provenance examples

**Purpose:** Real provenance files from the public reference deployment, lightly scrubbed, with a field-by-field explanation of what each value means in practice.

**Read this when:** you are writing code that reads or writes `*.provenance.json`, validating the output of a new workflow, or checking what the app will store for a run.

The schema itself (types, sources and rules) is defined in [processing-toolkit.md section 7](../../docs/10-components/processing-toolkit.md#7-provenance-json). This page explains concrete instances and does not repeat the schema.

## Files

| File | What it is | Produced by |
|---|---|---|
| [`dataset-run.provenance.example.json`](dataset-run.provenance.example.json) | Provenance of the Global 10-meter Seagrass dataset index (`stac-geoparquet`) | `csdr stac index`, then `csdr provenance dataset --post-to-database` |
| [`product-run.provenance.example.json`](product-run.provenance.example.json) | Provenance of the "Global Seagrass 10m by EEZ" product run (`parquet`) | `csdr products process-geometry` (327 geometries × 2 years), then `consolidate`, then `provenance product --post-to-database` |

### Origin and scrubbing

The files were fetched on 2026-11-24 from the public bucket of the reference deployment (`https://data.dev.sd17.org`):

- `https://csdr-public-dev.s3.ap-southeast-2.amazonaws.com/datasets/seagrass-global/0-0-1/seagrass-global.parquet.provenance.json`
- `https://csdr-public-dev.s3.ap-southeast-2.amazonaws.com/products/seagrass-global-eez/0-0-1/runs/7f13e889-9c74-5e98-b1cd-a499d9972d58/global_seagrass/f6a226f5-b518-4ece-b606-f0e29273b1d2.parquet.provenance.json`
- Geometry run that the product used, for comparison (not copied here): `https://csdr-public-dev.s3.ap-southeast-2.amazonaws.com/geometries/eez-v4/0-0-1/runs/3e55c4fd-c4cd-5a66-b32b-7bfafc31bc75/EEZ_land_union_v4_202410.parquet.provenance.json`

Only two changes were made, and the content is otherwise byte-for-byte the toolkit's output:

1. The AWS account ID and region in `imageTag` were replaced with `<account-id>` and `<region>`.
2. The bucket and prefix holding the source STAC items were shortened to `s3://<data-bucket>/global-seagrass-10m/...`.

The images were built from commit `ae898ed` (`0.0.0-504-gae898ed`), which is older than the `f6cda09` the docs were checked against. The provenance format did not change between the two commits. Only the `source.line` numbers moved (see below).

## File form and database form

The toolkit writes the **file form** next to the data. When `--post-to-database` is set, it also sends a modified copy to the app. The app stores that copy as the run's `provenanceJson`, and exposes it through `GET /api/v0/dataset-run/{id}` and `GET /api/v0/product-run/{id}`. On the reference deployment, both endpoints answer anonymously for these runs (checked 2026-11-24): dataset run `2e9e9d52-9f12-4aab-b805-620e71fed1b1` and product run `7f13e889-9c74-5e98-b1cd-a499d9972d58`.

| Field in the file | In the database `provenanceJson` | Why |
|---|---|---|
| `id` = parent dataset ID | `datasetId` (and no `id`) | `post_provenance` renames it (`csdr/app_integration.py`) |
| `id` = parent product ID | `productId` | Same rename |
| `productRunId` | `id` | The run ID becomes the primary key |
| `geometriesRunId` (geometry file) | `id` | Same, for geometries runs |
| `sourceMetadataUrl`, `provenanceUpdated` | kept inside `provenanceJson`, dropped from the top-level run columns | The top-level body removes them |

The database run also has `bounds` (datasets), `outputSummary` (products) and `mainRunId` on the parent. These fields do not come from the toolkit. See [running-a-workflow.md section 6](../../docs/30-processing/running-a-workflow.md#6-api-calls-the-toolkit-does-not-make).

## Field walk-through: dataset file

| Field | Value in the example | What it tells you |
|---|---|---|
| `id` | `bdd55294-...` | The app's **dataset** ID, created by hand before the workflow ran. It is not a run ID. Datasets have no run ID in storage paths |
| `dataType` | `stac-geoparquet` | Tells `process-geometry` to use the raster path (rustac search, then `odc.stac.load`) |
| `dataEtag`, `dataSize` | `7b36...`, `20736` | S3 `HEAD` of the index file at provenance time. A changed ETag means the index was rewritten after registration |
| `dataUrl` | `s3://csdr-public-dev/datasets/seagrass-global/0-0-1/seagrass-global.parquet` | The index that products read. It follows the layout `datasets/{slug}/{ver}/{index}.parquet` |
| `description` | `""` | Always empty. There is no CLI option for it |
| `imageCode` | `https://github.com/.../csdr-cloud-spatial/tree/ae898ed.../` | Exact source tree (from `IMAGE_REPO`). This is the code-version field |
| `imageTag` | `<account-id>.dkr.ecr.<region>.amazonaws.com/csdr/csdr-cloud-spatial:0.0.0-504-gae898ed` | The image that ran (from `IMAGE_TAG`). The tag is `git describe --tags` |
| `provenanceUrl` | `....parquet.provenance.json` | Where this file lives. It is always `{dataUrl}.provenance.json`, with the directory part lower-cased |
| `provenanceUpdated` | `2026-07-16T00:23:15.585482+00:00Z` | Write time. **Malformed**: it has both `+00:00` and `Z`. Strip the trailing `Z` before strict parsing |
| `workflowDag` | 1 step | One `stac index` step. See the step walk-through below |
| `workflowDagSimple` | `description`, `inputs`, `methods`, `outputs` | Human summary passed with `--workflow-dag-simple` and shown in the app's lineage view |
| `sourceMetadataUrl` | `https://zenodo.org/records/18612240` | Citation and metadata page for the source |
| `sourceUrl` | absent | **Known issue:** `--source-url` is always dropped by the toolkit |

## Field walk-through: product file

| Field | Value in the example | What it tells you |
|---|---|---|
| `id` | `f6a226f5-...` | The app's **product** ID. It is also the consolidated Parquet file name (`{product-id}.parquet`) |
| `dataType` | `parquet` | Always `parquet` for products |
| `dataUrl` | `.../products/seagrass-global-eez/0-0-1/runs/7f13e889-.../global_seagrass/f6a226f5-....parquet` | Layout `products/{slug}/{ver}/runs/{run_id}/{indicator-name}/{product-id}.parquet`. `global_seagrass` is the `indicator-name` (the asset key set by `stac index --asset-name`) |
| `productRunId` | `7f13e889-9c74-5e98-...` | The run ID passed with `--run-id`. It is the same in the path, in every per-geometry JSON and in the database. The `5` in the third group shows a UUIDv5 from `csdr helpers create-run-id` |
| `datasetRunId` | `2e9e9d52-...` | The dataset run this product used. It was copied in from the dataset registration (the toolkit does not persist it) |
| `geometriesRunId` | `3e55c4fd-...` | The geometries run whose `csdr-id`s became `geometryOutputId`s |
| `workflowDag[0]` | "Process 327 geometries for 2 years to compute indicators" | **Summary step** written by `consolidate` on behalf of the fan-out. `command` is a template with `{geometry_id}` and `{datetime}` placeholders. `source` points at `process_geometry` |
| `workflowDag[1]` | "Consolidate per-geometry-and-year results into a single product parquet" | The consolidate step itself |
| `workflowDagSimple.inputs[]` | `{description, type, run_id}` objects | Product inputs are typed and carry run IDs, unlike dataset inputs, which are plain strings |
| `workflowDagSimple.indicators[]` | `{description, indicator_id: "sum-seagrass-area", product_run_id}` | Indicator IDs must equal the app's indicator IDs and the `KNOWN_INDICATORS` keys |

The `process-geometry` command recorded in step 0 shows the settings that were actually used on the cluster:

- `--load-kwargs '{"resolution": 10, "crs": "epsg:6933", "chunks": {"x": 4096, "y": 4096}}'`
- `--use-dask --dask-opts '{"n_workers": 2, "threads_per_worker": 4, "memory_limit": "16GB"}'`
- `--no-overwrite`, so a retry skips the geometries that are already done.

This is a useful starting point for sizing; see [compute-placement.md](../../docs/30-processing/compute-placement.md).

## Step object walk-through

| Field | Example | Note |
|---|---|---|
| `label` | "Index 2 Global 10-meter Seagrass STAC items into a single parquet file" | Built in code from the inputs |
| `command` | `csdr stac index --source-stac-items ... --dataset-name Global 10-meter Seagrass --overwrite` | `sys.argv` joined with spaces, so **quoting is lost**. Do not re-execute it verbatim when values contain spaces or JSON |
| `inputs`, `outputs` | URLs and counts | Chosen per command. They are not the full argument list |
| `completed_at` | `...+00:00Z` | Same malformed timestamp format |
| `source.file` | `/code/csdr/cli_dataset_stac.py` | Path inside the image (`WORKDIR /code`) |
| `source.line` | `96` | First line of the function at commit `ae898ed`. At `f6cda09` the same function starts at line 98. The `github` permalink is pinned to the commit, so it still resolves |
| `source.github` | `https://github.com/.../blob/ae898ed.../csdr/cli_dataset_stac.py#L96` | Click-through to the exact code |
| `order` | `0` in the dataset file; `0` and `1` in the product file | The position within the pod that wrote it. On Argo every pod starts at 0, and the provenance step's `--workflow-dag` array order is the real sequence |

## Quick checks

```bash
# Required fields present and image identity set
jq -e '.id and .dataType and .dataUrl and .imageCode and .imageTag and (.workflowDag | length > 0)' dataset-run.provenance.example.json

# Product links to its inputs
jq '{productRunId, datasetRunId, geometriesRunId}' product-run.provenance.example.json

# Parse the malformed timestamps
jq -r '.provenanceUpdated | sub("Z$"; "")' product-run.provenance.example.json
```

## Proposed extension: `workflowTemplateUrl`

Today a provenance file records the image, the code commit and the commands. It does not record the Argo `WorkflowTemplate` that sequenced them, because the templates live in a private repository. [publishing-workflows-with-provenance.md](../../docs/30-processing/publishing-workflows-with-provenance.md) proposes an optional top-level `workflowTemplateUrl` field that points at a published copy of the template. It is **not** produced by the toolkit at `f6cda09`, and it is not present in these examples. See that document for the design.

## Related

- [Processing toolkit: provenance JSON](../../docs/10-components/processing-toolkit.md#7-provenance-json)
- [Running a workflow end to end](../../docs/30-processing/running-a-workflow.md)
- [Publishing workflows with provenance](../../docs/30-processing/publishing-workflows-with-provenance.md)
- [Workflow templates](../../docs/30-processing/workflow-templates.md)
- [API and data contract](../../docs/40-app-customisation/api-and-data-contract.md)
