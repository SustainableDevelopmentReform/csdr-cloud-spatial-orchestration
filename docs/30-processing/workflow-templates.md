# Argo WorkflowTemplates for the toolkit

**Purpose.** Describe the Argo `WorkflowTemplate` pattern that runs the `csdr` toolkit on the
cluster: the dataset, geometry and product template family, the conventions every template
follows, the provenance wiring, the known gotchas and the improvements to make in a rebuild.
**Read this when** you write, change, review or debug a dataset, geometry or product workflow, or
rebuild the `workflows/<env>/templates/` directory of a Flux repository.

Facts were checked in 2026-11 against the reference Flux repository (private) and
`csdr-cloud-spatial@f6cda09`. Copyable generic templates are in
[examples/argo/](../../examples/argo/README.md). Whether a job belongs on the cluster at all is
decided in [compute-placement.md](compute-placement.md).

## Contents

- [The template family](#the-template-family)
- [Common spec header](#common-spec-header)
- [Conventions](#conventions)
- [Secrets and identity](#secrets-and-identity)
- [Provenance DAG convention](#provenance-dag-convention)
- [Dataset templates](#dataset-templates)
- [Geometry templates](#geometry-templates)
- [Product wrapper](#product-wrapper)
- [Products engine](#products-engine)
- [Gotchas](#gotchas)
- [Recommended improvements for a rebuild](#recommended-improvements-for-a-rebuild)
- [Run and debug](#run-and-debug)
- [Add a new template](#add-a-new-template)

## The template family

Three tiers, all running the same toolkit image with `command: [csdr]`:

| Tier | Name | One per | Produces | Reference count (2026-11) |
|---|---|---|---|---|
| Dataset | `dataset-<name>` | source dataset version | STAC-GeoParquet or GeoParquet index (+ PMTiles), provenance JSON, dataset run in the app | 8, plus one shared engine `datasets-<family>` called by thin `dataset-*` wrappers |
| Geometry | `geometry-<name>` | boundary set version | GeoParquet + PMTiles under `runs/<run-id>/`, provenance JSON, geometries run and every geometry output in the app | 5 |
| Product wrapper | `product-<dataset>-<geometry>` | (dataset, geometry) pair | nothing itself; holds data and calls the engine | 18 |
| Products engine | `products-<dataset>` | dataset family | per-(geometry, year) indicator values, consolidated product parquet, provenance JSON, product run and outputs in the app | 6 |

```mermaid
flowchart TB
    subgraph D["dataset-name"]
        D1["extract / cache<br/>(optional)"] --> D2["index"] --> D3["provenance dataset<br/>(posts run)"]
    end
    subgraph G["geometry-name"]
        G0["create-run-id"] --> G1["cache"] --> G2["convert zip-to-parquet"] --> G3["provenance geometry<br/>(posts run + outputs)"]
    end
    subgraph W["product-dataset-geometry (wrapper: data only)"]
        W1["templateRef"]
    end
    subgraph E["products-dataset (engine)"]
        E0["create-run-id"] --> E1["list-geometries-years"]
        E1 --> E2["process-geometry<br/>withParam fan-out,<br/>one pod per (geometry, year)"]
        E2 --> E3["consolidate"] --> E4["provenance product<br/>(posts run + outputs)"]
    end
    W1 --> E0
    D3 -. "dataset provenance URL + dataset run id" .-> W
    G3 -. "geometry provenance URL + geometries run id" .-> W
```

Datasets and geometries are independent and can run in any order. A product run needs one
finished dataset run and one finished geometries run, identified by their provenance URLs and run
ids in the wrapper's parameters.

## Common spec header

Every template in the reference starts like this (generic form; differences from the reference are
in [examples/argo/README.md](../../examples/argo/README.md#differences-from-the-reference-deployment)):

```yaml
spec:
  entrypoint: workflow-entrypoint
  serviceAccountName: argo-workflow-sa          # Terraform-created, IRSA to the data bucket
  podGC:
    strategy: OnWorkflowCompletion              # engines and wrappers: OnPodSuccess (keep failed pods)
  ttlStrategy:
    secondsAfterCompletion: 86400               # reference: 300
  podMetadata:
    annotations:
      karpenter.sh/do-not-disrupt: "true"       # Karpenter must not consolidate a node mid-step
  nodeSelector:
    karpenter.sh/capacity-type: spot            # all batch work on spot
  parallelism: 32                               # engines and wrappers only
  arguments:
    parameters:
      - name: image
        value: <registry>/csdr-cloud-spatial:<pinned-tag>   # reference: image-name + image-tag=latest
      - name: overwrite
        value: --no-overwrite                   # passed verbatim to every csdr command
      - name: workflow-dag-simple
        value: '{"description": "...", "inputs": [...], "methods": [...], "outputs": [...]}'
```

| Field | Meaning |
|---|---|
| `entrypoint` | Always `workflow-entrypoint`, a `dag` (or a `steps` call in wrappers). |
| `serviceAccountName` | `argo-workflow-sa`. Its IRSA role grants S3 read/write on the data bucket and write on the log bucket. |
| `podGC` | When pods are deleted. `OnPodSuccess` keeps failed pods for `kubectl logs` and events. |
| `ttlStrategy` | When the Workflow object is deleted. Without the controller's workflow archive, this is when the run disappears from the UI. |
| `karpenter.sh/do-not-disrupt` | Pod annotation that blocks voluntary node disruption while the pod runs. Spot interruptions still happen; retries handle them. |
| `nodeSelector` spot | Cheap capacity. Every step must tolerate being killed and re-run. |
| `parallelism` | Cap on concurrent pods in one Workflow. Bounds the node fleet a single product run can launch. |
| `image` | The toolkit image. Pin it (see [Recommended improvements](#recommended-improvements-for-a-rebuild)). The image must have `IMAGE_REPO` and `IMAGE_TAG` baked in, or provenance steps fail ([processing-toolkit.md](../10-components/processing-toolkit.md)). |
| `overwrite` | `--no-overwrite` (default: skip outputs that exist) or `--overwrite`. It is a whole CLI flag, inserted as its own argument in every step. |
| `workflow-dag-simple` | Human-readable JSON summary of the workflow, stored in the provenance and shown in the app. |

## Conventions

**Object storage layout.** The version is encoded only in the prefix (`0-0-1`), never as a separate
parameter.

| Kind | Prefix | Notes |
|---|---|---|
| Dataset | `s3://<data-bucket>/datasets/<name>/<version>/` | No run id in the path, by design. Index at `<file>.parquet`, provenance at `<file>.parquet.provenance.json`, optional `<file>.pmtiles`, extracted data under `data/`. |
| Geometry | `s3://<data-bucket>/geometries/<name>/<version>/` | Source zip under `raw/`. Outputs under `runs/<run-id>/<stem>.parquet`, `.pmtiles`, `.parquet.provenance.json`. |
| Product | `s3://<data-bucket>/products/<dataset>-<geometry>/<version>/` | Per-(geometry, year) parts and the consolidated `<indicator-path-name>/<product-id>.parquet` under `runs/<run-id>/`. |

**Run ids.** Geometry and product workflows start with `csdr helpers create-run-id`, which writes a
new UUID (derived from the current timestamp) to `/tmp/run_id.txt`. The template exposes it as an
output parameter and passes it to later steps as `{{ tasks.create-run-id.outputs.parameters.run-id }}`.
Dataset workflows do not create a run id in the path.

**References between workflows.** Downstream workflows refer to upstream outputs by **provenance
JSON URL** (`...parquet.provenance.json`) plus explicit run ids (`dataset-run-id`,
`geometries-run-id`). Never by "latest".

**Entity ids.** `dataset-id`, `geometry-id`, `product-id` and indicator ids are UUIDs of records
that must already exist in the app. Create them in the console or through the API first; the
provenance step registers a *run* against an existing entity and fails otherwise. See
[adding-a-dataset.md](adding-a-dataset.md).

**Data passing.** No Argo input/output artifacts. All data moves through S3 URLs given as
parameters; the only Argo-managed artifacts are archived pod logs. No volumes, tolerations or GPUs
in any processing template.

## Secrets and identity

- Only **provenance** steps get credentials for the app: env `CSDR_API_HOSTNAME` and `CSDR_API_KEY`
  from Secret `csdr-api`, keys `csdr-api-hostname` and `csdr-api-key`
  ([catalogue-api-secret.example.yaml](../../examples/argo/catalogue-api-secret.example.yaml)).
  Provenance is the only step that writes to the catalogue, and it does so through the app API
  (`x-api-key`), never through SQL.
- AWS access comes from IRSA on `argo-workflow-sa`. No AWS keys appear in templates, and none should.
- Nothing secret belongs in parameter defaults.

```yaml
env:
  - name: CSDR_API_HOSTNAME
    valueFrom:
      secretKeyRef: {name: csdr-api, key: csdr-api-hostname}
  - name: CSDR_API_KEY
    valueFrom:
      secretKeyRef: {name: csdr-api, key: csdr-api-key}
```

## Provenance DAG convention

The provenance JSON records every step that produced an output. Steps run in separate pods, so
the record is passed through Argo parameters:

1. Each `csdr` command that should appear in provenance calls `write_step()`
   (`csdr-cloud-spatial/csdr/provenance.py`), which writes `/tmp/provenance-steps/step-NNNN.json`.
   In a fresh pod the first file is `step-0000.json`.
2. The template exports that file as an output parameter:

   ```yaml
   outputs:
     parameters:
       - name: provenance-step
         valueFrom:
           path: /tmp/provenance-steps/step-0000.json
   ```

3. The DAG passes all upstream step records to the provenance step as one JSON array:

   ```yaml
   - name: workflow-dag
     value: "[{{ tasks.cache.outputs.parameters.provenance-step }}, {{ tasks.convert.outputs.parameters.provenance-step }}]"
   ```

4. The provenance step passes it as `--workflow-dag "{{ inputs.parameters.workflow-dag }}"`,
   together with `--workflow-dag-simple`.

Fan-out steps do not write step records (one per pod would be thousands). In products,
`consolidate` writes two: a summary of the `process-geometry` fan-out (`step-0000.json`) and the
consolidation itself (`step-0001.json`); both are passed on.

**Run-id placeholders.** A product's `workflow-dag-simple` names its inputs' run ids, which are only
known at run time. The wrapper writes the literal tokens `DATASET_RUN_ID_PLACEHOLDER`,
`GEOMETRY_RUN_ID_PLACEHOLDER` and `PRODUCT_RUN_ID_PLACEHOLDER`, and the engine's provenance step
replaces them with an Argo expression:

```yaml
- "{{= sprig.replace('DATASET_RUN_ID_PLACEHOLDER', workflow.parameters['dataset-run-id'], sprig.replace('GEOMETRY_RUN_ID_PLACEHOLDER', workflow.parameters['geometries-run-id'], sprig.replace('PRODUCT_RUN_ID_PLACEHOLDER', inputs.parameters['run-id'], workflow.parameters['workflow-dag-simple']))) }}"
```

## Dataset templates

Base shape (DAG):

| Task | Depends | Command | Typical requests |
|---|---|---|---|
| `extract` (if the source needs unpacking or reprojection) | - | `csdr <family> extract --source-location <src> --target-location <tgt>/data {{overwrite}}` | 1 CPU; memory sized to the largest source file (16Gi where files reach 12 GB) |
| `index` | `extract.Succeeded` | `csdr <family> index --source-location <tgt>/data --target-location <tgt> [--write-pmtiles] {{overwrite}}` | 1-2 CPU, 2Gi |
| `provenance` | `index.Succeeded` | `csdr provenance dataset --id <dataset-uuid> --dataset-url <tgt>/<file>.parquet [--pmtiles-url ...] --dataset-type stac-geoparquet\|geoparquet --source-url <url> --source-metadata-url <url> {{overwrite}} --post-to-database --workflow-dag [...] --workflow-dag-simple <json>` | 250m-1 CPU, 512Mi |

Variants in the reference:

| Variant | Steps | When |
|---|---|---|
| Cache, list, fan-out extract | `csdr <family> cache --source-locations <csv of zip URLs> --out-file /tmp/cached_files.json` -> a small script step turns the file into a JSON list -> `extract` with `withParam` (one pod per zip, e.g. 8Gi / 4 CPU) -> `index` (STAC-GeoParquet) -> `provenance` | Many large source archives (the mangrove-extent family). Two dataset versions share one `datasets-<family>` engine through `templateRef`, the same wrapper/engine split as products. |
| STAC API | `csdr <family> index` searches a STAC API and writes STAC-GeoParquet -> `provenance` | Source already published as COGs behind a STAC API. |
| Static STAC items | `csdr stac index --source-stac-items <csv of item JSON URLs> --target-location --target-filename --asset-name --dataset-name` -> `provenance --dataset-type stac-geoparquet` | Source is a static STAC catalogue. A STAC API search cannot crawl one, so list the item URLs. `--asset-name` renames the asset key, which becomes the variable name products load. Example: [dataset-template.yaml](../../examples/argo/dataset-template.yaml). |

## Geometry templates

| Task | Depends | Command | Requests |
|---|---|---|---|
| `create-run-id` | - | `csdr helpers create-run-id` -> `/tmp/run_id.txt` | set them (the reference sets none) |
| `cache` | `create-run-id.Succeeded` | `csdr <family> cache --source-url <zip URL> --target-location <tgt>/raw {{overwrite}}` (keeps the source file name) | 1 CPU, 512Mi |
| `convert` | `cache.Succeeded` | `csdr convert zip-to-parquet --source-zip-location <tgt>/raw/<file>.zip --source-internal-path-name <dir>/<file>.shp --name-field <FIELD> --target-location <tgt>/runs/<run-id> {{overwrite}} --create-pmtiles` | 1 CPU; memory above the zip size (the zip is read into memory) |
| `provenance` | `convert.Succeeded` | `csdr provenance geometry --id <geometry-uuid> --run-id <run-id> --geometry-url .../runs/<run-id>/<file>.parquet --pmtiles-url .../<file>.pmtiles --geometry-type geoparquet --source-url .. --source-metadata-url .. {{overwrite}} --batch-size=50 --post-to-database --post-geometry-outputs --post-geometry-in-bulk --workflow-dag [...] --workflow-dag-simple ..` | 1 CPU, 1Gi |

`convert` names its output after the shapefile (`<file>.shp` -> `<file>.parquet`).
`--post-geometry-outputs` registers every individual geometry in the app; products cannot reference
geometries that were not posted.

**Filter-by-name variant.** A boundary set that is a subset of an existing one (for example one
region's zones out of a global set) replaces `cache` and `convert` with
`csdr helpers filter-geometries-by-name` over an existing geometry run's parquet, then runs
`provenance geometry` as usual.

Example: [geometry-template.yaml](../../examples/argo/geometry-template.yaml).

## Product wrapper

One `steps` entry that calls the engine with
`templateRef: {name: products-<dataset>, template: workflow-entrypoint}` and passes every parameter
through. Because `templateRef` copies only the engine's template, the engine's
`{{ workflow.parameters.* }}` resolve against the **wrapper's** arguments, and the wrapper's
spec-level fields (`serviceAccountName`, `podGC`, `ttlStrategy`, `podMetadata`, `nodeSelector`,
`parallelism`) are the ones that apply. A wrapper must therefore declare every parameter the engine
reads and repeat the spec header.

| Parameter | Meaning |
|---|---|
| `image` | Toolkit image, pinned. |
| `product-id` | UUID of the existing product record. |
| `dataset-provenance-url` | `s3://<data-bucket>/datasets/<d>/<version>/<file>.parquet.provenance.json`. |
| `dataset-run-id` | Run id of that dataset run. |
| `geometry-provenance-url` | `s3://<data-bucket>/geometries/<g>/<version>/runs/<run-id>/<file>.parquet.provenance.json`. |
| `geometries-run-id` | Run id of that geometries run. |
| `exclude-geometries` | Comma-separated geometry UUIDs to skip: huge or irrelevant polygons (for example polar or continental shapes with no data). Empty for none. |
| `target-location` | `s3://<data-bucket>/products/<d>-<g>/<version>`. |
| `indicators-to-extract` | JSON: `{"<indicator-id>": {"indicator-name": "<variable>", "indicator-value": <class value>}}`. `indicator-name` is the variable `odc.stac.load` produces (the STAC asset key); `indicator-value` the class value to count, for categorical rasters. |
| `indicator-path-name` | Sub-folder and consolidate key. Must equal `indicator-name`. |
| `years` | Comma-separated years to process. Each must match item datetimes in the dataset. |
| `load-kwargs` | JSON keyword arguments for `odc.stac.load`, e.g. `{"resolution": 10, "crs": "epsg:6933", "chunks": {"x": 4096, "y": 4096}}`. Use an equal-area CRS for area indicators. |
| `process-geometry-memory` | Integer base memory unit for `process-geometry` (see the engine). |
| `overwrite` | `--no-overwrite` or `--overwrite`. |
| `workflow-dag-simple` | Summary JSON with the three `*_RUN_ID_PLACEHOLDER` tokens. |

Example: [product-wrapper-template.yaml](../../examples/argo/product-wrapper-template.yaml).

## Products engine

| Task | Depends | Command | Resources |
|---|---|---|---|
| `create-run-id` | - | `csdr helpers create-run-id` | small; set requests |
| `list-geometries-years` | `create-run-id.Succeeded` | `csdr products list-geometries-years --geometry-provenance-url .. --exclude-ids .. --years .. --out-file /tmp/geometries-years.json` -> JSON list of `{"id", "year"}` | 500m-1 CPU, 512Mi |
| `process-geometry` | `list-geometries-years.Succeeded`, `withParam` over that list | `csdr products process-geometry --geometry-id {{item.id}} --product-id .. --run-id .. --geometry-provenance-url .. --dataset-provenance-url .. --target-location <tgt>/runs/<run-id> --indicators-to-extract .. --datetime-string-match {{item.year}} --load-kwargs .. {{overwrite}} --use-dask --dask-opts '{"n_workers": 2, "threads_per_worker": 4, "memory_limit": "<N>GB"}'` | escalated by `podSpecPatch`, below |
| `consolidate` | `process-geometry.Succeeded` | `csdr products consolidate --product-id .. --location <tgt>/runs/<run-id> --geometry-provenance-url .. --dataset-provenance-url .. --indicator-name <indicator-path-name>` | 1 CPU, 1Gi |
| `provenance` | `consolidate.Succeeded` | `csdr provenance product --product-id .. --product-url <tgt>/runs/<run-id>/<indicator-path-name>/<product-id>.parquet --run-id .. --geometries-run-id .. --dataset-run-id .. {{overwrite}} --post-to-database --workflow-dag [...] --workflow-dag-simple <sprig-replaced>` | 250m-1 CPU, 512Mi |

**`process-geometry` resilience settings** (reference values):

| Setting | Value | Notes |
|---|---|---|
| `activeDeadlineSeconds` | 1500 (5400 for the heaviest family) | Per attempt. Not escalated. |
| `retryStrategy` | `limit: 3`, `retryPolicy: Always`, `backoff: {duration: 1s, maxDuration: 1h30m}` | `Always` also retries spot interruptions and evictions. `maxDuration` must exceed the sum of all attempts' deadlines (the heaviest family uses limit 5 and 4h). |
| Memory request / limit | `factor x base x 2` Gi / `factor x base x 4` Gi, factor 1, 8, 32 by attempt | Set in `podSpecPatch` with `{{= asInt(retries) ... }}`. With base 1: 2/4, 16/32, 64/128 Gi. One family uses `retries + 1` (1x, 2x, 3x, 4x) instead. |
| CPU request / limit | 4 / 6 (8 / 12 for the heaviest family) | |
| `ephemeral-storage` request | 4Gi (heaviest family) | Reserves node disk for Dask spill so the scheduler spreads pods. |
| Dask `memory_limit` | `factor x base` GB per worker, 2 workers | Scales with the attempt. |
| GDAL / CPL env | `GDAL_HTTP_TIMEOUT=600`, `GDAL_HTTP_CONNECTTIMEOUT=120`, `GDAL_HTTP_MAX_RETRY=10`, `GDAL_HTTP_RETRY_DELAY=2`, `CPL_CURL_MAX_RETRY=10`, `CPL_CURL_RETRY_DELAY=2`, `CPL_CURL_DNS_CACHE_TIMEOUT=3600`, `CPL_CURL_GZIP=YES`, `GDAL_DISABLE_READDIR_ON_OPEN=EMPTY_DIR`, `RES_OPTIONS=timeout:30 attempts:5 rotate single-request-reopen` | Resilience for thousands of concurrent remote COG reads. |

`process-geometry-memory` is passed to the fan-out task as an **input parameter**: the retry
expressions in `podSpecPatch` and `args` did not work with the workflow parameter directly.

Example: [products-engine-template.yaml](../../examples/argo/products-engine-template.yaml).

## Gotchas

1. **`indicator-name` must equal the STAC asset key, and `indicator-path-name` must equal
   `indicator-name`.** `odc.stac.load` names the variable after the asset key; `process-geometry`
   writes under that name and `consolidate` looks under `indicator-path-name`. If they differ,
   `consolidate` finds no files. Rename the asset at dataset time (`csdr stac index --asset-name`)
   rather than overriding bands later.
2. **Retries escalate memory, not the deadline.** A geometry that times out times out the same way
   on every retry. Size `activeDeadlineSeconds` to the largest geometry's tile count, or exclude
   it with `exclude-geometries`.
3. **Request `ephemeral-storage`.** Dask spills to node disk. In the reference, nodes had only about
   16 GB allocatable ephemeral storage (see the disk known issue in
   [cluster-flux-argo.md](../10-components/cluster-flux-argo.md#known-issues-in-the-reference-deployment-checked-2026-11)),
   and unspread pods caused DiskPressure evictions.
4. **The top retry must fit a node.** `32 x base x 4` Gi is the last attempt's limit and
   `32 x base x 2` Gi its request. If no instance type in the Karpenter NodePool has that much
   memory, the last attempt stays `Pending` until the deadline.
5. **Keep `--dask-opts` on one line.** Historic runs failed with
   `ValueError: could not convert string to float: '8GB\n'`: a trailing newline from a folded YAML
   scalar ended up inside `memory_limit`. Use the strip indicator (`>-`) or a single-quoted
   one-line string. (The current reference templates use `>-`; the failing runs are inferred to
   predate that.)
6. **Image size against cold nodes.** The toolkit image is about 0.85 GB. With
   `imagePullPolicy: Always`, every pod pulls it, and on a fresh spot node the pull alone can take
   minutes, consuming deadlines and node disk. Pin the image and use `IfNotPresent`.
7. **`overwrite` is a flag, not a boolean.** Pass `-p overwrite=--overwrite`, not `true`.
8. **Wrappers must repeat everything.** See [Product wrapper](#product-wrapper). A parameter
   missing from the wrapper fails at submission with an unresolved `workflow.parameters` reference.
9. **Short TTL hides history.** With `secondsAfterCompletion: 300` and no workflow archive, a run is
   gone from the UI five minutes after it ends. Only its pod logs remain in the artifact bucket.

## Recommended improvements for a rebuild

1. **Pin the image** by tag or, better, digest, and use `imagePullPolicy: IfNotPresent`. Promote a
   new toolkit version by changing one parameter in a reviewed pull request.
2. **Batch `process-geometry`.** The public product runs in the reference started about 135,000
   `process-geometry` pods; most per-(geometry, year) pods did under 30 s of work (median about
   9 s in a sample of pod logs), yet each one pulled the image, scheduled on spot and started a
   Dask cluster. Fan out one pod per geometry covering all years, or N geometries per pod, so that
   each pod does minutes of work. One way without changing the toolkit:

   - call `list-geometries-years` with a single year to get one item per geometry;
   - replace the `process-geometry` container with a script that loops over the years:

   ```yaml
   - name: process-geometry-all-years
     inputs:
       parameters: [{name: geometry-id}, {name: run-id}, {name: target-location}, {name: process-geometry-memory}]
     activeDeadlineSeconds: 7200          # now covers every year of the geometry
     retryStrategy: {limit: 3, retryPolicy: Always, backoff: {duration: 1s, maxDuration: 8h}}
     script:
       image: "{{ workflow.parameters.image }}"
       command: [bash]
       env:                               # JSON goes through env vars, not into the script text
         - {name: YEARS, value: "{{ workflow.parameters.years }}"}
         - {name: INDICATORS, value: "{{ workflow.parameters.indicators-to-extract }}"}
         - {name: LOAD_KWARGS, value: "{{ workflow.parameters.load-kwargs }}"}
       source: |
         set -euo pipefail
         IFS=',' read -ra years <<< "$YEARS"
         for y in "${years[@]}"; do
           csdr products process-geometry \
             --geometry-id "{{ inputs.parameters.geometry-id }}" \
             --product-id "{{ workflow.parameters.product-id }}" \
             --run-id "{{ inputs.parameters.run-id }}" \
             --geometry-provenance-url "{{ workflow.parameters.geometry-provenance-url }}" \
             --dataset-provenance-url "{{ workflow.parameters.dataset-provenance-url }}" \
             --target-location "{{ inputs.parameters.target-location }}" \
             --indicators-to-extract "$INDICATORS" \
             --datetime-string-match "$y" \
             --load-kwargs "$LOAD_KWARGS" \
             {{ workflow.parameters.overwrite }}
         done
   ```

   This is a sketch, not a tested template: add the `podSpecPatch` and `--use-dask --dask-opts`
   from the engine, and check that the image has `bash`. With `--no-overwrite` a retry skips years
   already written. A cleaner long-term fix is a toolkit option that processes several years or
   geometries in one process.

   **Proposed toolkit form** (csdr-cloud-spatial PR #171, checked 2026-11-26 at `5309b77`): N
   geometries per pod for one year, without a shell loop.

   - `csdr products list-geometries-years ... --batch-size N --out-file /tmp/geometries-years.json`
     emits `[{"year": "2020", "ids": "<id1>,...,<idN>"}, ...]`.
   - The fan-out task runs `csdr products process-geometry --geometry-ids "{{item.ids}}"
     --datetime-string-match "{{item.year}}" ...` with `withParam` over that list. Under
     `--no-overwrite`, ids already written are skipped, so a retried pod resumes.

   Sketch: [products-engine-batched.example.yaml](../../examples/argo/products-engine-batched.example.yaml).
   It is untested and needs an image built from the pull request branch. Size
   `activeDeadlineSeconds` and memory for the largest geometry in a batch.
3. **Enable the workflow archive** (`controller.persistence.archive: true`) and lengthen
   `ttlStrategy` to a day. See [cluster-flux-argo.md](../10-components/cluster-flux-argo.md#argo-workflows).
4. **Set requests (and memory limits) on every step**, including `create-run-id`, so the scheduler
   and Karpenter size nodes correctly.
5. **Do not put queue polling in templates.** For work that arrives through the app (one item at a
   time, seconds of compute), do not create a `CronWorkflow` that starts a pod every minute to ask
   for work. Run a long-running poller, or submit a Workflow only when work is enqueued. See
   [compute-placement.md](compute-placement.md) and
   [cronworkflow-poller.example.yaml](../../examples/argo/cronworkflow-poller.example.yaml).
6. **Parameterise file names** instead of hard-coding them in step arguments (the generic geometry
   example has `zip-file-name`, `internal-shapefile`, `output-stem`).

## Run and debug

Full procedure: [running-a-workflow.md](running-a-workflow.md). The essentials:

```sh
# submit from a template, override parameters, follow progress
argo -n argo submit --from workflowtemplate/product-<dataset>-<geometry> \
  -p years=2020,2024 -p overwrite=--no-overwrite --watch

argo -n argo list                         # recent workflows
argo -n argo get <workflow-name>          # node tree, messages, retries
argo -n argo logs <workflow-name> --follow
kubectl -n argo logs <pod-name> -c main   # one step, if the pod still exists
kubectl -n argo describe pod <pod-name>   # OOMKilled, eviction, image pull, scheduling

# re-run: failed nodes only, or everything again
argo -n argo retry <workflow-name>
argo -n argo submit --from workflowtemplate/<template-name> -p overwrite=--overwrite
```

| Symptom | Likely cause |
|---|---|
| Provenance step fails with an authentication or 404 error | `csdr-api` Secret missing or wrong, or the entity UUID does not exist in the app. |
| Provenance step fails about `IMAGE_REPO`/`IMAGE_TAG` | Image built without the provenance build arguments. |
| `consolidate` succeeds but the product is empty, or fails with no files | `indicator-path-name` does not equal `indicator-name`. |
| `process-geometry` attempts all fail at the same time limit | Deadline too short for that geometry; retries do not extend it. |
| `OOMKilled` on attempt 3-4 / `Pending` until deadline | Base memory too high for the largest node, or genuinely huge geometry: exclude it. |
| Evicted, `ephemeral-storage` | Small node disks plus Dask spill; request `ephemeral-storage`. |
| Step slow to start on a new node | Image pull. Pin and use `IfNotPresent`. |

Outputs land under the prefixes in [Conventions](#conventions). The registered run, its provenance
and its outputs are visible in the app; see
[publishing-workflows-with-provenance.md](publishing-workflows-with-provenance.md).

## Add a new template

1. Make sure the entity exists in the app (dataset, geometries, product and its indicators) and
   note its UUID. See [adding-a-dataset.md](adding-a-dataset.md).
2. Copy the closest member of the family: an existing template in `workflows/<env>/templates/` or
   the generic one in [examples/argo/](../../examples/argo/README.md). For a product on an existing
   dataset family, copy a wrapper only; for a new family, also copy an engine.
3. Change `metadata.name`, the entity UUIDs, the source and target URLs (new version prefix for a
   new version), the provenance URLs and run ids, the indicator mapping and `workflow-dag-simple`.
4. Register the file in `workflows/<env>/templates/kustomization.yaml`. A file that is not listed is
   never applied.
5. Render locally (`kubectl kustomize workflows/<env> > /dev/null`, and `argo lint --offline <file>`
   if you have the CLI), then open a pull request to the deploy branch.
6. After merge, check `flux get kustomizations workflows` is `Ready`, find the template in the Argo
   UI, submit it, and verify the outputs in S3 and the run in the app.
7. Never `kubectl apply` a template by hand to "test it first": Flux does not prune objects it did
   not apply, and the copy lingers.

## Related

- [compute-placement.md](compute-placement.md)
- [running-a-workflow.md](running-a-workflow.md)
- [publishing-workflows-with-provenance.md](publishing-workflows-with-provenance.md)
- [adding-a-dataset.md](adding-a-dataset.md)
- [generic-data-ingestion.md](generic-data-ingestion.md)
- [../10-components/processing-toolkit.md](../10-components/processing-toolkit.md)
- [../10-components/cluster-flux-argo.md](../10-components/cluster-flux-argo.md)
- [../../examples/argo/README.md](../../examples/argo/README.md)
