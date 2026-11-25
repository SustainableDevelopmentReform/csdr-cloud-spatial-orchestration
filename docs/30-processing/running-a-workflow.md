# Running a workflow end to end

**Purpose:** The canonical sequence that takes one geometry set, one dataset and one product from source data to visible results in the app. It is written as a procedure an agent can run on a laptop, and it maps the same steps onto an Argo `WorkflowTemplate`.

**Read this when:** you are producing or re-producing a product, testing a new dataset or template locally, or debugging why results are missing in the app.

Checked against `csdr-cloud-spatial@f6cda09` and app API 0.3.3 (2026-11). Command options are documented in [processing-toolkit.md](../10-components/processing-toolkit.md#5-cli-reference), and are not repeated here.

The worked example uses public inputs that the toolkit's `Makefile` already uses:

- **Geometry:** Marine Regions EEZ v4 (`csdr eez cache`).
- **Dataset:** Digital Earth Pacific seagrass, from a STAC API (`csdr seagrass index`).
- **Product:** seagrass area per EEZ, using the indicator `sum-seagrass-area`.

Substitute your own sources by following [adding-a-dataset.md](adding-a-dataset.md).

```mermaid
flowchart LR
  A[Create geometries, dataset,<br/>product, indicator in app] --> G1[eez cache] --> G2[convert zip-to-parquet] --> G3[provenance geometry<br/>--post-to-database<br/>--post-geometry-outputs]
  A --> D1[seagrass index] --> D2[provenance dataset<br/>--post-to-database]
  G3 --> P1[list-geometries-years]
  D2 --> P1
  P1 --> P2[process-geometry<br/>x geometries x years] --> P3[consolidate] --> P4[provenance product<br/>--post-to-database]
  P4 --> F[set-as-main-run x3<br/>refresh-summary<br/>visibility]
```

## Prerequisites

1. The toolkit is installed with `uv sync`, and GDAL, tippecanoe, `jq` and `curl` (7.76 or later) are on `PATH`. See [processing-toolkit.md](../10-components/processing-toolkit.md#2-install).
2. A running app, either:
   - local: API on `http://localhost:4000`, UI on `http://localhost:3000` (see [local-development.md](../20-deployment/local-development.md)); or
   - remote: `https://<app-host>`.
3. An API key (`<api-key>`), created at `/console/me/api-keys`. Its owner must:
   - be `org_admin` (or `super_admin`) in the organisation that will own the records; and
   - on a production-mode app (`NODE_ENV=production`), have two-factor authentication enabled. Otherwise every write returns 403.
4. A storage root:
   - Local disk: `./cache`. This needs no credentials, but the app cannot display maps for local files.
   - Real S3: `s3://<data-bucket>`. This needs AWS credentials with write access, and the bucket must be **public-read** for the SedonaDB reads and for the app's browser. See [connecting-the-app-to-data.md](../20-deployment/connecting-the-app-to-data.md).
   - Custom S3 endpoints (MinIO, SeaweedFS) are **not** supported by the toolkit.
5. Enough local resources for `process-geometry`. Use a coarse resolution (100 to 500 m) and a few geometries on a laptop. See [compute-placement.md](compute-placement.md).

## Procedure

Run every command from the root of the `csdr-cloud-spatial` checkout, in one bash (4+) or zsh shell, with `set -euo pipefail`. Provenance files store relative `dataUrl` values verbatim, and step files live in `/tmp/provenance-steps/`.

### 1. Set up the shell

```bash
set -euo pipefail
cd csdr-cloud-spatial
source .venv/bin/activate

# App
export CSDR_API_HOSTNAME="http://localhost:4000"     # or https://<app-host>; no /api/v0 suffix
export CSDR_API_KEY="<api-key>"
API="$CSDR_API_HOSTNAME/api/v0"

# Provenance identity (mandatory, see processing-toolkit.md section 3)
export IMAGE_REPO="https://github.com/SustainableDevelopmentReform/csdr-cloud-spatial/tree/$(git rev-parse HEAD)/"
export IMAGE_TAG="local"

# Storage root: local disk, or s3://<data-bucket>. Lower case only.
ROOT="./cache"
# For S3 also export AWS_ACCESS_KEY_ID / AWS_SECRET_ACCESS_KEY / AWS_SESSION_TOKEN / AWS_DEFAULT_REGION

# Start with no stale provenance steps
rm -rf /tmp/provenance-steps

# Small API helper. It sends the same auth header the toolkit sends.
# Do NOT add x-sdf-active-organization-id here: the toolkit cannot send it, so the
# parent records must land in the organisation the server resolves without it.
api() {
  local method="$1" path="$2"; shift 2
  curl -sS --fail-with-body -X "$method" "$API$path" \
    -H "x-api-key: $CSDR_API_KEY" -H "Content-Type: application/json" "$@"
}
api GET /healthcheck
```

### 2. Create the parent records in the app

The toolkit only creates runs and outputs. Create the parents first, either in the UI (the console pages under `/console`, e.g. `/console/geometries`) or through the API as below.

Supplying your own IDs keeps them known to the shell. Create schemas accept an optional client `id`. Posting an ID that already exists returns 500, so skip the POST for records that already exist.

```bash
GEOM_ID="$(uuidgen | tr 'A-Z' 'a-z')"
DATASET_ID="$(uuidgen | tr 'A-Z' 'a-z')"
PRODUCT_ID="$(uuidgen | tr 'A-Z' 'a-z')"
INDICATOR_ID="sum-seagrass-area"     # must equal a KNOWN_INDICATORS key in csdr/cli_products.py

api POST /geometries -d "$(jq -n --arg id "$GEOM_ID" '{
  id: $id, name: "Global EEZ v4 (test)",
  description: "Marine Regions EEZ land union v4",
  sourceUrl: "https://marineregions.org/downloads.php",
  sourceMetadataUrl: "https://marineregions.org/sources.php"}')" | jq '.data.id'

api POST /dataset -d "$(jq -n --arg id "$DATASET_ID" '{
  id: $id, name: "DEP Seagrass (test)",
  description: "Digital Earth Pacific Sentinel-2 seagrass",
  sourceUrl: "https://data.digitalearthpacific.org/#dep_s2_seagrass/0-2-0",
  sourceMetadataUrl: "https://data.digitalearthpacific.org/#dep_s2_seagrass/0-2-0"}')" | jq '.data.id'

api POST /product -d "$(jq -n --arg id "$PRODUCT_ID" --arg d "$DATASET_ID" --arg g "$GEOM_ID" '{
  id: $id, name: "DEP Seagrass by EEZ (test)", datasetId: $d, geometriesId: $g}')" | jq '.data.id'

# Indicators are global by ID. Create it only if it does not exist yet.
if ! api GET "/indicator/$INDICATOR_ID" >/dev/null 2>&1; then
  api POST /indicator/measured -d "$(jq -n --arg id "$INDICATOR_ID" '{
    id: $id, name: "Seagrass Area", unit: "m²", description: "Total area of seagrass."}')" | jq '.data.id'
fi
```

Responses use the envelope `{statusCode, message, data}`. Validation errors return 422 with `data.issues`.

### 3. Geometry steps

```bash
GEOM_SLUG="eez-v4"; GEOM_VER="0-0-1"
csdr helpers create-run-id
GEOM_RUN_ID="$(cat /tmp/run_id.txt)"
GEOM_RUN_DIR="$ROOT/geometries/$GEOM_SLUG/$GEOM_VER/runs/$GEOM_RUN_ID"
export GEOM_URL="$GEOM_RUN_DIR/EEZ_land_union_v4_202410.parquet"
GEOM_PROV="$GEOM_URL.provenance.json"

# 3a. Cache the source zip (no run ID in the raw path)
csdr eez cache --target-location "$ROOT/geometries/$GEOM_SLUG/$GEOM_VER/raw" --no-overwrite

# 3b. Convert to GeoParquet (+ PMTiles). --name-field must have unique, non-blank values.
csdr convert zip-to-parquet \
  --source-zip-location "$ROOT/geometries/$GEOM_SLUG/$GEOM_VER/raw/EEZ_land_union_v4_202410.zip" \
  --source-internal-path-name "EEZ_land_union_v4_202410/EEZ_land_union_v4_202410.shp" \
  --target-location "$GEOM_RUN_DIR" \
  --name-field UNION \
  --create-pmtiles --overwrite

# 3c. Provenance + register the geometries run and one geometry output per feature
PMTILES_ARGS=()
# Only when ROOT is s3:// AND the app's PMTILES_ALLOWED_ORIGINS contains https://<data-bucket>.s3.amazonaws.com:
# PMTILES_ARGS=(--pmtiles-url "$GEOM_RUN_DIR/EEZ_land_union_v4_202410.pmtiles")
csdr provenance geometry \
  --id "$GEOM_ID" --run-id "$GEOM_RUN_ID" \
  --geometry-url "$GEOM_URL" --geometry-type geoparquet \
  ${PMTILES_ARGS[@]+"${PMTILES_ARGS[@]}"} \
  --source-metadata-url "https://marineregions.org/sources.php" \
  --post-to-database --post-geometry-outputs --batch-size 50 --overwrite \
  --workflow-dag-simple '{"description": "Prepare the Global Exclusive Economic Zone boundaries.", "inputs": ["Global EEZ boundaries zipped shapefile"], "methods": ["Convert zipped shapefile and write to database"], "outputs": ["Parquet", "PMTiles", "Database records"]}'
```

`csdr helpers create-run-id` is the same run ID generator that Argo uses. Any unique lower-case string works.

If `--pmtiles-url` points at local disk, or at an origin the app does not allow, the run POST fails with 422 `Invalid PMTiles URL`. In that case, leave it out.

### 4. Dataset steps

```bash
DS_SLUG="seagrass"; DS_VER="0-0-1"
DS_DIR="$ROOT/datasets/$DS_SLUG/$DS_VER"

# 4a. Index the STAC API collection into STAC-Geoparquet (writes $DS_DIR/dep_s2_seagrass.parquet)
csdr seagrass index --stac-api-url "https://stac.prod.digitalearthpacific.io" --target-location "$DS_DIR" --overwrite
DS_URL="$DS_DIR/dep_s2_seagrass.parquet"
DS_PROV="$DS_URL.provenance.json"

# 4b. Provenance + register a dataset run. The run ID is only logged, so capture stderr.
csdr provenance dataset \
  --id "$DATASET_ID" --dataset-url "$DS_URL" --dataset-type stac-geoparquet \
  --source-metadata-url "https://data.digitalearthpacific.org/#dep_s2_seagrass/0-2-0" \
  --post-to-database --overwrite \
  --workflow-dag-simple '{"description": "Prepare the Digital Earth Pacific Seagrass dataset at 10m resolution.", "inputs": ["DEP Seagrass STAC collection"], "methods": ["Index STAC items to STAC-Geoparquet"], "outputs": ["STAC-Geoparquet"]}' \
  2>&1 | tee /tmp/csdr-dataset-provenance.log

DATASET_RUN_ID="$(grep -o 'dataset_run_id: [0-9a-f-]\{36\}' /tmp/csdr-dataset-provenance.log | tail -n1 | awk '{print $2}')"
# Fallback: the newest run of this dataset
[ -n "$DATASET_RUN_ID" ] || DATASET_RUN_ID="$(api GET "/dataset/$DATASET_ID/runs?sort=createdAt&order=desc&size=1" | jq -r '.data.data[0].id')"
echo "DATASET_RUN_ID=$DATASET_RUN_ID"
```

Other dataset shapes use the same pattern: write the index, then run `provenance dataset`.

- Static STAC items: `csdr stac index --source-stac-items <a.json>,<b.json> --target-location "$DS_DIR" --target-filename <slug> --asset-name <band>`.
- Zipped GeoTIFFs: `csdr gmw cache`, then `csdr gmw extract` (once per zip, with an **absolute** target path), then `csdr gmw index`.

See [adding-a-dataset.md](adding-a-dataset.md).

Steps 3 and 4 are independent and can run in either order.

### 5. Product steps

```bash
PRODUCT_SLUG="seagrass-eez"; PRODUCT_VER="0-0-1"
csdr helpers create-run-id
PRODUCT_RUN_ID="$(cat /tmp/run_id.txt)"
PRODUCT_RUN_DIR="$ROOT/products/$PRODUCT_SLUG/$PRODUCT_VER/runs/$PRODUCT_RUN_ID"
INDICATOR_NAME="seagrass"      # band / asset name in the dataset; also the output folder name
INDICATORS="{\"$INDICATOR_ID\": {\"indicator-name\": \"$INDICATOR_NAME\", \"indicator-value\": 1}}"
YEARS="2020"                   # comma-separated; the DEP seagrass collection covers 2017-2024 per Makefile comments

# 5a. Fan-out list: [{"year": "...", "id": "<csdr-id>"}, ...]
csdr products list-geometries-years \
  --geometry-provenance-url "$GEOM_PROV" --years "$YEARS" \
  --out-file /tmp/geometries-years.json
jq length /tmp/geometries-years.json

# Optional on a laptop: list names and pick a few small geometries
python - <<'EOF'
import os
from csdr.io import read_geospatial_file
df = read_geospatial_file(os.environ["GEOM_URL"])
print(df[["csdr-id", "csdr-name"]].sort_values("csdr-name").to_string(index=False))
EOF
# then e.g.: SELECTED_IDS="<csdr-id>,<csdr-id>"
```

```bash
# 5b. Process each (geometry, year). --no-overwrite makes re-runs skip finished items.
jq -c --arg sel "${SELECTED_IDS:-}" \
  '.[] | select(($sel == "") or (.id as $i | ($sel | split(",") | index($i))))' \
  /tmp/geometries-years.json |
while read -r item; do
  GID="$(jq -r .id <<<"$item")"; YEAR="$(jq -r .year <<<"$item")"
  csdr products process-geometry \
    --product-id "$PRODUCT_ID" --run-id "$PRODUCT_RUN_ID" \
    --geometry-provenance-url "$GEOM_PROV" --dataset-provenance-url "$DS_PROV" \
    --target-location "$PRODUCT_RUN_DIR" \
    --indicators-to-extract "$INDICATORS" \
    --datetime-string-match "$YEAR" \
    --load-kwargs '{"resolution": 100, "crs": "epsg:6933"}' \
    --geometry-id "$GID" --no-overwrite
done

# 5c. Consolidate into one parquet ( --indicator-name must equal the folder used above )
csdr products consolidate \
  --product-id "$PRODUCT_ID" --location "$PRODUCT_RUN_DIR" \
  --geometry-provenance-url "$GEOM_PROV" --dataset-provenance-url "$DS_PROV" \
  --indicator-name "$INDICATOR_NAME" --overwrite
PRODUCT_URL="$PRODUCT_RUN_DIR/$INDICATOR_NAME/$PRODUCT_ID.parquet"

# 5d. Provenance + register the product run and its outputs
csdr provenance product \
  --product-url "$PRODUCT_URL" --product-id "$PRODUCT_ID" --run-id "$PRODUCT_RUN_ID" \
  --dataset-run-id "$DATASET_RUN_ID" --geometries-run-id "$GEOM_RUN_ID" \
  --post-to-database --overwrite \
  --workflow-dag-simple "$(jq -cn --arg d "$DATASET_RUN_ID" --arg g "$GEOM_RUN_ID" --arg p "$PRODUCT_RUN_ID" --arg i "$INDICATOR_ID" '{
    description: "Intersect DEP Seagrass with EEZ boundaries to calculate seagrass area per EEZ.",
    inputs: [{description: "DEP Seagrass raster dataset 10m", type: "dataset", run_id: $d},
             {description: "Global EEZ boundaries", type: "geometry", run_id: $g}],
    methods: ["Intersect and calculate area (per EEZ, per year)"],
    outputs: ["Seagrass per EEZ Product"],
    indicators: [{description: "Seagrass Area (m²)", indicator_id: $i, product_run_id: $p}]}')"
```

Use the same `--run-id` for `process-geometry` and `provenance product`. Product outputs are posted in one request per (indicator, timePoint), containing every geometry processed.

### 6. API calls the toolkit does not make

```bash
# Main runs ("Set as latest version" in the UI)
api POST "/geometries-run/$GEOM_RUN_ID/set-as-main-run" | jq '.data.id'
api POST "/dataset-run/$DATASET_RUN_ID/set-as-main-run"  | jq '.data.id'
api POST "/product-run/$PRODUCT_RUN_ID/set-as-main-run"  | jq '.data.id'

# Product summary (charts, listings and public visibility depend on it)
api POST "/product-run/$PRODUCT_RUN_ID/refresh-summary" | jq -r '.message'

# Optional: dataset bounds for the data library's bounds filter (minX/minY/maxX/maxY, EPSG:4326)
# api PATCH "/dataset-run/$DATASET_RUN_ID" -d '{"bounds": {"minX": 130, "minY": -30, "maxX": 200, "maxY": 20}}'

# Optional: visibility (default is private). Check the impact first.
api GET "/product/$PRODUCT_ID/visibility-impact" | jq '.data'
for path in "/geometries/$GEOM_ID" "/dataset/$DATASET_ID" "/product/$PRODUCT_ID" "/indicator/measured/$INDICATOR_ID"; do
  api PATCH "$path/visibility" -d '{"visibility": "public"}' | jq -r '.message'
done
```

Order matters:

1. Set the main runs.
2. Refresh the summary.
3. Change visibility. A product can become `public` or `global` only once it has a main run with an output summary.

The visibility values are `private`, `public` and `global`. The indicator may already be visible if it was created earlier, and it may belong to another organisation, in which case the PATCH returns 403. Skip it in that case.

### 7. Verify

```bash
# Runs exist and point at the files
api GET "/geometries-run/$GEOM_RUN_ID" | jq '.data | {id, dataUrl, provenanceUrl, dataType}'
api GET "/dataset-run/$DATASET_RUN_ID"  | jq '.data | {id, dataUrl, provenanceUrl, dataType}'
api GET "/product-run/$PRODUCT_RUN_ID"  | jq '.data | {id, datasetRunId: .datasetRun.id, geometriesRunId: .geometriesRun.id, outputSummary}'

# Geometry output count equals the number of features with a geometry
api GET "/geometries-run/$GEOM_RUN_ID/outputs?size=1" | jq '.data.totalCount'

# Product values
api GET "/product-run/$PRODUCT_RUN_ID/outputs/export?indicatorId=$INDICATOR_ID" | jq '.data | if type == "array" then length else . end'

# Main runs are set
api GET "/product/$PRODUCT_ID" | jq '.data.mainRunId'

# Provenance files exist next to the data
for f in "$GEOM_PROV" "$DS_PROV" "$PRODUCT_URL.provenance.json"; do
  case "$f" in
    s3://*) aws s3 ls "$f" ;;
    *)      jq '{id, dataType, dataUrl, imageCode, imageTag, n_steps: (.workflowDag | length)}' "$f" ;;
  esac
done
```

Expected results:

- `outputSummary.outputCount` equals (geometries processed) × (years).
- `outputSummary.indicators[0].indicator.id` equals `$INDICATOR_ID`.
- Every provenance file has a non-empty `workflowDag`.

The exact shape of the `outputs/export` response is not documented here. Inspect it once with `jq .`.

## Mapping the sequence to an Argo WorkflowTemplate

On the cluster, each `csdr` command becomes one template step running the toolkit image. Template conventions, resources and the private reference templates are described in [workflow-templates.md](workflow-templates.md). This table covers the mapping only.

| Local step | Argo equivalent | Notes |
|---|---|---|
| `helpers create-run-id` | A step whose output parameter reads `/tmp/run_id.txt` | One for the geometries run and one for the product run |
| `eez cache`, `convert ...`, `seagrass index`, `gmw index`, `stac index` | One step each. Each exposes its step file(s) as output parameters (`valueFrom.path: /tmp/provenance-steps/step-0000.json`) | Each pod has its own `/tmp`, so the steps do not accumulate |
| `gmw extract` per zip | `withParam` over the cached file list | Writes no step |
| `products list-geometries-years` | A step with `--out-file /tmp/geometries-years.json`, exposed as an output parameter | Very long lists can hit Argo or Kubernetes size limits (inferred). Writing to S3 and reading it back is the alternative |
| `products process-geometry` loop | `withParam: "{{tasks.list.outputs.parameters.list}}"` with `--geometry-id {{item.id}} --datetime-string-match {{item.year}}`, bounded by `parallelism`, with `retryStrategy` and `--no-overwrite` | The heavy step. Size the memory and deadline here |
| `products consolidate` | One step exposing **two** step files (`step-0000.json` and `step-0001.json`) | The summary step for process-geometry, then consolidate |
| `provenance ...` | Final step with `--workflow-dag '[{{...step}}, {{...step}}]'` and `CSDR_API_HOSTNAME`/`CSDR_API_KEY` from a Secret | The only step that needs the API key. Without `--workflow-dag`, the DAG is empty |
| Dataset run ID for products | A workflow parameter, set by hand from the dataset provenance log or the API | It is not written to any file |
| Section 6 API calls | Not done by the reference templates. Add a final `curl` step, or do them by hand | See [publishing-workflows-with-provenance.md](publishing-workflows-with-provenance.md) |

Skeleton of the step wiring. This is a generic illustration, not a copy of the private templates:

```yaml
- name: convert
  outputs:
    parameters:
      - name: step
        valueFrom: {path: /tmp/provenance-steps/step-0000.json}
- name: provenance
  inputs:
    parameters:
      - name: workflow-dag   # "[{{tasks.cache.outputs.parameters.step}}, {{tasks.convert.outputs.parameters.step}}]"
  container:
    command: [csdr]
    args: [provenance, geometry, --workflow-dag, "{{inputs.parameters.workflow-dag}}", "..."]
    env:
      - {name: CSDR_API_KEY, valueFrom: {secretKeyRef: {name: csdr-api, key: csdr-api-key}}}
      - {name: CSDR_API_HOSTNAME, valueFrom: {secretKeyRef: {name: csdr-api, key: csdr-api-hostname}}}
```

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `GitHub URL for provenance step is not available. Make sure the COMMIT environment variable is set ...` at the end of a command | `IMAGE_REPO` unset or `unknown` (the message names the wrong variable) | `export IMAGE_REPO=https://github.com/SustainableDevelopmentReform/csdr-cloud-spatial/tree/<sha>/`. The data was already written, so re-run with `--no-overwrite` to write the step only |
| `IMAGE_REPO and IMAGE_TAG environment variables must be set for provenance.` | Either one is unset or `unknown`. This also happens in a locally built image without build args | Export both, or rebuild with `--build-arg COMMIT=... --build-arg DOCKER_IMAGE=...` |
| `Unsupported dataset type: not-set` | `--dataset-type` or `--geometry-type` was omitted | Pass `stac-geoparquet`, `geoparquet` or `parquet` (`geoparquet` for geometries) |
| `API key must be provided in CSDR_API_KEY environment variable` | Key not exported in the process that runs `csdr` | `export CSDR_API_KEY=...` |
| Run POST returns **500** on a re-run | The geometries or product run ID already exists (no upsert; the primary-key violation surfaces as 500) | Use a new run ID, or `DELETE /api/v0/{geometries,product}-run/{id}` first (not possible for a main run) |
| Every dataset re-run creates another dataset run | Dataset run IDs are always generated by the database | Expected behaviour. Delete the extra runs, or ignore them and set the main run explicitly |
| **422** `Invalid PMTiles URL` (`origin is not allowed`, `must resolve to HTTPS`, `cannot target local or private network hosts`) | `--pmtiles-url` is a local path, or its origin is not in the app's `PMTILES_ALLOWED_ORIGINS` (empty by default, which rejects everything) | Leave `--pmtiles-url` out, or add `https://<data-bucket>.s3.amazonaws.com` to `PMTILES_ALLOWED_ORIGINS` and restart the app |
| **403** `User is not authorized` | The key owner is not `org_admin` in the organisation that owns the parent record; or the parent was created in another organisation; or the app is in production mode and the owner has no 2FA | Create the parents with the same key and no org header, give the user `org_admin`, or enable 2FA for the key owner |
| Geometry bulk POST fails on `geometry_name_per_run` (unique constraint) | `--name-field` has duplicate values. `convert` only prints a warning | Choose a unique column, or dedupe the source. Re-convert, then re-register under a new run ID |
| Product run POST is rejected | `--dataset-run-id` or `--geometries-run-id` does not belong to the product's dataset or geometries | Use runs of the dataset and geometries the product was created with |
| Product output POST is rejected for an unknown `geometryOutputId` | Geometry outputs were not posted (`--post-geometry-outputs` missing), or the geometry was re-converted (new `csdr-id`s) after the product was processed | Register geometry outputs for the same geometries run that `--geometry-provenance-url` points to |
| `Unknown indicator to extract` | The key is not in `KNOWN_INDICATORS` | Use a listed key, or add one ([adding-a-dataset.md](adding-a-dataset.md)). Proposed (csdr-cloud-spatial PR #171, checked 2026-11-26 at `5309b77`): the indicator registry accepts any key that matches a family, the error lists the families, and `csdr helpers indicator-families` prints them |
| `Indicator <name> not found in dataset. Available: [...]` | `indicator-name` is not the band or asset key | Use one of the names listed. For `stac index` data, set it with `--asset-name` |
| `Either datetime or datetime_string_match must be set` | Neither datetime option was passed | Pass `--datetime-string-match <year>` |
| `Geometry id '<id>' not found in geometry file` | The `csdr-id` comes from another conversion run | Regenerate the list with `list-geometries-years` from the current geometry provenance |
| `consolidate`: `No valid product data found` | `--indicator-name` or `--location` does not match where `process-geometry` wrote | Use the same `indicator-name` (or `many-indicators`) and the run folder |
| `consolidate`: `... provenance URL mismatch` | The provenance URLs are compared as strings, e.g. `./cache/...` against an absolute path | Pass byte-identical URLs to both commands |
| `process-geometry` killed (exit 137, `Killed`), or the Dask worker dies | Out of memory for the geometry at that resolution | Use a coarser `resolution`; add `"chunks": {"x": 2048, "y": 2048}` to `--load-kwargs`; add `--use-dask --dask-opts '{"n_workers": 1, "threads_per_worker": 2, "memory_limit": "4GB"}'`; or run on the cluster ([compute-placement.md](compute-placement.md)) |
| `AssertionError: ... spans the whole world` | The x dimension of the loaded data exceeds 1,000,000 pixels | Use a coarser resolution, or check for antimeridian-crossing geometry |
| SedonaDB cannot read an `s3://` geometry or partition | Reads are unsigned and fixed to `ap-southeast-2` | Make the object public-read in that region, or use local disk |
| Files appear under a lower-case path | The path is lower-cased (known issue) | Use lower-case slugs and prefixes only |
| `HTTPStore does not support writing files` | The target is an `http(s)://` URL | Write to local disk or `s3://` |
| `seagrass index` exits with status 1 | The STAC search returned 0 items | Check the STAC API URL and collection |
| A `provenance ...` command hangs | `requests.post` has no timeout | Check connectivity to `CSDR_API_HOSTNAME`. After killing it, check which records were created before retrying |
| Provenance `workflowDag` contains steps from an earlier run | Stale `/tmp/provenance-steps/` | `rm -rf /tmp/provenance-steps` before each workflow |

## Related

- [Processing toolkit reference](../10-components/processing-toolkit.md)
- [Adding a dataset, geometry or product](adding-a-dataset.md)
- [Workflow templates](workflow-templates.md)
- [Compute placement](compute-placement.md)
- [Publishing workflows with provenance](publishing-workflows-with-provenance.md)
- [Connecting the app to data](../20-deployment/connecting-the-app-to-data.md)
- [API and data contract](../40-app-customisation/api-and-data-contract.md)
- [Provenance examples](../../examples/provenance/README.md)
