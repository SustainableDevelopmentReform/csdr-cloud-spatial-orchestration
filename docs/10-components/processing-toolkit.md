# Processing toolkit (`csdr-cloud-spatial`)

**Purpose:** Reference for the public processing toolkit `csdr-cloud-spatial`: its CLI `csdr`, environment, storage conventions, provenance format, app registration and Docker image.

**Read this when:** you need to run, script, containerise or change any `csdr` command, read or write a provenance file, or work out why a run did not register in the app.

Facts were checked against `csdr-cloud-spatial@f6cda09` (2026-11-20) unless stated otherwise. File paths are relative to the root of the public repository `https://github.com/SustainableDevelopmentReform/csdr-cloud-spatial`.

Notes and sections marked **Proposed** describe open pull requests to the toolkit, checked at their head commits on 2026-11-26. None of it is on `main`. The summary is in [section 14](#14-proposed-changes-in-open-pull-requests-checked-2026-11-26).

---

## 1. What it is and what it is not

`csdr-cloud-spatial` is a Python package (distribution name `csdr-pipeline`, import package `csdr`, console script `csdr = csdr.cli:app`, `pyproject.toml`). The CLI is built with Typer. Every sub-command group is registered in `csdr/cli.py`.

What it does:

- Copies source data into object storage or onto local disk (`cache`).
- Converts the data into cloud-native formats: COG, STAC-Geoparquet, GeoParquet and PMTiles (`extract`, `index`, `convert`).
- Computes indicator values per geometry and time point (`products process-geometry`), then consolidates them into one Parquet file (`products consolidate`).
- Writes a provenance JSON next to each final data file (`provenance ...`).
- Registers **runs** and **outputs** in the web app through its HTTP API (`provenance ... --post-to-database`).

What it does not do:

- It never creates **datasets**, **geometries** (geometry sets), **products** or **indicators** in the app. These parent records must exist first. Create them in the app UI or with `POST /api/v0/dataset`, `/geometries`, `/product` and `/indicator/measured`. See [running-a-workflow.md](../30-processing/running-a-workflow.md).
- It never sets a run as the main run, never refreshes a product summary, and never changes visibility. See [section 9.4](#94-what-the-toolkit-does-not-do).
- It does not orchestrate itself. Sequencing and fan-out come from Make (`Makefile`, for local work), an Argo `WorkflowTemplate` (cluster), or a shell script (VM or laptop).
- It holds no database credentials. Its only route to the database is the app API, authenticated with an API key.

## 2. Install

Requirements: Python >= 3.11 (`pyproject.toml`), plus the system binaries **GDAL** and **tippecanoe**. tippecanoe is needed by `convert zip-to-parquet --create-pmtiles` and `aca index --write-pmtiles`.

```bash
git clone https://github.com/SustainableDevelopmentReform/csdr-cloud-spatial.git
cd csdr-cloud-spatial
# System dependencies (macOS example)
brew install gdal tippecanoe
# Python dependencies, including the dev group (pytest, ruff, moto ...)
uv sync
source .venv/bin/activate
csdr --help
csdr version
```

Notes:

- `uv sync` installs the `dev` dependency group. `uv sync --no-dev` installs runtime dependencies only, which is what the Docker image does.
- **Known issue:** `README.md` suggests `pip install -e ".[dev]"` and `uv pip install --editable '.[dev]'`. Neither installs the dev tools, because `dev` is a `[dependency-groups]` group, not an optional extra. Use `uv sync`. The README's Poetry instructions are also untested: there is no `[tool.poetry]` table.
- The package version comes from git through hatch-vcs and is written to `csdr/_version.py`, which is git-ignored. A checkout without `.git` cannot compute its version.
- `csdr` logs at INFO level to **stderr** (`csdr/cli.py`). Capture stderr if you need values such as the dataset run ID (see [section 9.3](#93-order-of-operations)).

## 3. Environment variables

| Variable | Required by | Default | Meaning |
|---|---|---|---|
| `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_SESSION_TOKEN` | any `s3://` read or write | none | Standard boto3 credential chain (`Boto3CredentialProvider` in `csdr/io.py`). Profiles, SSO and IRSA (web identity) also work. Not needed for local-disk-only runs. |
| `AWS_DEFAULT_REGION` | `s3://` access | none | The README sets `ap-southeast-2`. SedonaDB reads ignore it (see the known issues). |
| `AWS_NO_SIGN_REQUEST` | optional | unset | `YES` lets GDAL and odc-stac read public COGs without credentials (`tests/test_product.py`). Unverified whether obstore honours it. |
| `CSDR_API_HOSTNAME` | `provenance ... --post-to-database` | `http://localhost:4000` | Base URL of the app **without** `/api/v0`. A trailing `/` is stripped. Read when the module is imported (`csdr/app_integration.py`). |
| `CSDR_API_KEY` | `provenance ... --post-to-database` | none | App API key, sent as the `x-api-key` header. If it is missing, the command raises `CSDRException` before any request is sent. |
| `IMAGE_REPO` | **every** command that calls `write_step`, and every `provenance` command | `unknown` in the image | URL of the source tree at the exact commit, e.g. `https://github.com/SustainableDevelopmentReform/csdr-cloud-spatial/tree/<commit>/`. Becomes `imageCode`, and is used to build the `source.github` permalinks in workflow steps. |
| `IMAGE_TAG` | every `provenance` command | `unknown` in the image | Container image reference that ran the code. Becomes `imageTag`. Use `local` for laptop runs. |
| `COMMIT` | nobody | `unknown` | Exported by the Dockerfile, but no Python code reads it. |

`IMAGE_REPO` and `IMAGE_TAG` are mandatory:

- `get_image_state()` (`csdr/provenance.py`) raises `IMAGE_REPO and IMAGE_TAG environment variables must be set for provenance.` when either one is unset or `unknown`.
- `write_step()` raises when `IMAGE_REPO` is unset or `unknown`. Its message wrongly says "Make sure the COMMIT environment variable is set". It raises **after** the command has done its work, so the data is written but the command exits non-zero.
- The README's local setup does not mention either variable. For a laptop run:

```bash
export IMAGE_REPO="https://github.com/SustainableDevelopmentReform/csdr-cloud-spatial/tree/$(git rev-parse HEAD)/"
export IMAGE_TAG=local
```

If your working tree has uncommitted changes, `imageCode` will point at code that differs from what actually ran. Commit first if the provenance must be exact.

The app API itself also accepts `x-sdf-active-organization-id`, which selects the organisation for users who belong to several. The toolkit **does not send it**, so the app uses the key owner's persisted active organisation, falling back to their first membership. See [api-and-data-contract.md](../40-app-customisation/api-and-data-contract.md).

## 4. Storage URLs

Every `--*-location` and `--*-url` option goes through `get_store_with_prefix_from_url()` in `csdr/io.py`, which uses obstore:

| URL form | Store | Notes |
|---|---|---|
| `s3://bucket/prefix` | `S3Store` with boto3 credentials | Read and write. |
| `http://...`, `https://...` | `HTTPStore` | Read only. Writing JSON raises `HTTPStore does not support writing files`. |
| `file:///abs/path` | `LocalStore` | Read and write. |
| anything else (`./cache/...`, `/abs/path`) | `LocalStore` on `os.path.abspath(path)` | Read and write. Relative paths resolve against the current directory. |

Rules that follow from the code:

- **Known issue: the path is lower-cased.** `url.rstrip("/").lower()` runs before the store is built. Callers usually split off the file name first, so the directory part is lower-cased and the file name is kept. As a result:
  - A mixed-case S3 prefix resolves to a different, lower-case prefix.
  - An absolute local path with capitals (for example `/Users/me/...`) becomes `/users/me/...`. That still works on macOS's default case-insensitive filesystem but fails on Linux.
  - Relative paths are safe as long as the relative part is lower case, because `abspath` adds the current directory after lower-casing.
  - `provenanceUrl` is built from the store, so it comes out lower-cased. `dataUrl` is the argument verbatim.
  - Use lower-case slugs and prefixes everywhere.
- **Run every command from the same working directory.** Provenance files store `dataUrl` exactly as you passed it, so a relative `./cache/...` URL only resolves from that directory.
- **There is no custom S3 endpoint support.** No option or variable sets an endpoint for `get_store_with_prefix_from_url`. SedonaDB reads are hard-coded to `aws.skip_signature=True, aws.region=ap-southeast-2` (`csdr/cli_products.py`, `csdr/products.py`). COG reads go through GDAL. The tests use moto with a hand-built `S3Store(endpoint=...)` (`tests/conftest.py`), but production code cannot. In practice, "local" means **local disk or real AWS S3**. MinIO or SeaweedFS might work for some obstore paths through standard AWS endpoint variables, but this is unverified, and the Sedona and GDAL paths would still fail.
- **Mixed mode works**: read from S3 and write locally (for example the Makefile target `product-seagrass-eez-process-geometry-read-s3-write-local`).
- Geometry Parquet files and vector dataset partitions are read by SedonaDB **unsigned**, so they must be on local disk or in a public-read bucket.
- `exists()` works for files only, not prefixes.

## 5. CLI reference

Conventions for the tables below:

- "req" means required.
- Boolean options are Typer pairs: `--overwrite/--no-overwrite`, `--use-dask/--no-use-dask`, and so on.
- "Step" means the command calls `write_step()` and appends a step file under `/tmp/provenance-steps/` (see [section 7.2](#72-workflowdag-step-object)).
- Source file names are under `csdr/`.

`csdr version` prints the package version.

### 5.1 Datasets

#### `csdr gmw cache` (`cli_dataset_gmw.py`)

Copies Global Mangrove Watch source zips to a target location concurrently. A file is skipped if the target exists with the same size and `--no-overwrite` is set.

| Option | Default | Notes |
|---|---|---|
| `--source-locations` | req | Comma-separated source URLs |
| `--target-location` | req | Folder. Each file is written as `{target}/{basename(url) without ?query}` |
| `--overwrite` | `False` | |
| `--max-concurrent` | `32` | |
| `--out-file` | none (stdout) | Writes a JSON list of the target URLs with Python `open()`, so it must be a **local path**. The Makefile uses `/tmp/cached_files.json` |

Step: "Cache Global Mangrove Watch source zip files".

#### `csdr gmw extract` (`cli_dataset_gmw.py`)

Reads **one whole zip into memory**. For each `.tif` it writes a COG `{target}/{name}.tif` and a STAC item `{target}/{name}.stac-item.json` (collection `gmw`, asset key `mangrove`). The datetime comes from the filename year for `_v3` files and is fixed to 2020 for `_v4` files.

| Option | Default | Notes |
|---|---|---|
| `--source-location` | req | Folder that contains the zip |
| `--source-zip-name` | req | One zip file name (one invocation per zip, so Argo fans out) |
| `--target-location` | req | Local paths are made absolute so that STAC hrefs are absolute |
| `--overwrite` | `True` | |
| `--max-concurrent` | `32` | |

No step: this command fans out, and `gmw index` writes a summary step for it.

#### `csdr gmw index` (`cli_dataset_gmw.py`)

Recursively lists `*.stac-item.json` under the source and writes STAC-Geoparquet `{target}/gmw.parquet` with `rustac`.

| Option | Default | Notes |
|---|---|---|
| `--source-location` | req | Folder of extracted COGs and STAC items |
| `--target-location` | req | Folder |
| `--overwrite` | `True` | |

Steps: "Extract N STAC items with all COGs from GMW source zips" (attributed to `extract_gmw`) and "Index GMW STAC items into a single parquet file".

#### `csdr seagrass index` (`cli_dataset_seagrass.py`)

Searches a STAC API for the hard-coded collection `dep_s2_seagrass` and writes `{target}/dep_s2_seagrass.parquet`. Exits with status 1 if the search returns 0 items.

| Option | Default | Notes |
|---|---|---|
| `--stac-api-url` | req | e.g. `https://stac.prod.digitalearthpacific.io` |
| `--target-location` | req | Folder |
| `--overwrite` | `True` | |

Step: "Index DEP Seagrass STAC collection into a single parquet file".

#### `csdr ace index` (`cli_dataset_ace.py`)

The de facto generic "STAC API collection to STAC-Geoparquet" indexer. It is also used for DEP Mangroves (Makefile `dataset-dep-mangrove-index-local`). Writes `{target}/{target-filename}.parquet`.

| Option | Default | Notes |
|---|---|---|
| `--source-stac-url` | req | STAC API root URL. The help text wrongly says "S3 path" |
| `--stac-collection` | req | Collection ID |
| `--target-location` | req | Folder |
| `--target-filename` | req | Without extension |
| `--overwrite` | `True` | |
| `--dataset-name` | `Digital Earth Australia Coastal Ecosystems` | Used only in the step label |

Step: "Index {dataset-name} STAC collection into a single parquet file".

#### `csdr stac index` (`cli_dataset_stac.py`)

Dataset-agnostic indexer for **static** STAC item JSON documents (no STAC API needed). Writes `{target}/{target-filename}.parquet`. No Makefile target uses it yet. The reference deployment's Global Seagrass dataset was built with it (see [examples/provenance](../../examples/provenance/README.md)).

| Option | Default | Notes |
|---|---|---|
| `--source-stac-items` | req | Comma-separated item JSON URLs (local, `http(s)://` or `s3://`) |
| `--target-location` | req | Folder |
| `--target-filename` | req | Without extension |
| `--asset-name` | none | Renames each item's single asset key. This fixes the variable name that `odc.stac.load` produces, which you then use as `indicator-name`. Raises if an item has more than one asset |
| `--dataset-name` | `STAC` | Used in the step label and in logs |
| `--overwrite` | `True` | |

Step: "Index N {dataset-name} STAC items into a single parquet file".

#### `csdr aca extract` (`cli_dataset_aca.py`)

Finds every `*.zip` under the source, reads each one **fully into memory**, and writes every member to `{target}/{zip-stem}/{member-path}`. A zip is skipped if `{zip-stem}/Reef-Extent/reefextent.gpkg` already exists. There is no `aca cache` command: the zips must already be in the source folder.

| Option | Default | Notes |
|---|---|---|
| `--source-location` | req | Folder of zips |
| `--target-location` | req | Folder |
| `--overwrite` | `True` | |
| `--max-concurrent` | `16` | |

Step: "Extract ACA reef extent zip files into individual region folders".

#### `csdr aca index` (`cli_dataset_aca.py`)

Merges every `reefextent.gpkg` into `{target}/reefextent.parquet`. If `--write-pmtiles` is set, it also writes `{target}/reefextent.pmtiles`. It then writes spatial partitions `{target}/partition/reefextent_{lonbin}_{latbin}.parquet` on an 18 by 18 degree grid, keyed by centroid. **With `--overwrite` it first deletes every existing `partition/*.parquet`.**

| Option | Default | Notes |
|---|---|---|
| `--source-location` | req | Output folder of `aca extract` |
| `--target-location` | req | Folder |
| `--overwrite` | `True` | |
| `--write-pmtiles` | `True` | Needs tippecanoe |

Step: "Merge per-region Reef Extent geopackages into a combined parquet and pmtiles file".

#### `csdr buildings index` (`cli_dataset_buildings.py`)

Lists `country_iso=*/…parquet` files of the Google-Microsoft Open Buildings data on Source Cooperative (unsigned reads, `us-east-1`). It reads only the Parquet footers to get each file's bounding box, then writes `{target}/buildings.parquet` with the columns `country_code, s2_code, url, s3_url, minx, miny, maxx, maxy, bbox_wkt, geometry` (EPSG:4326). The building data itself stays at the source.

| Option | Default | Notes |
|---|---|---|
| `--source-location-s3` | `s3://vida/google-microsoft-open-buildings/geoparquet/by_country_s2/` | |
| `--source-proxy` | `https://data.source.coop/` | |
| `--target-location` | req | Folder |
| `--overwrite` | `True` | |
| `--max-concurrent` | `32` | |

Step: "Index building footprint parquet files from Source Coop into a single bounding-box parquet".

### 5.2 Geometries

Each geometry source has a `cache` command only. Conversion is the generic `convert zip-to-parquet`.

| Command | `--source-url` default | `--target-location` default | Writes | Step label |
|---|---|---|---|---|
| `csdr eez cache` (`cli_geometry_eez.py`) | a mirror of `EEZ_land_union_v4_202410.zip` (see code) | `./cache/geometries/eez-v4/0-0-1/raw` | `{target}/{basename}`. Skips when sizes match, **even with `--overwrite`** | "Cache EEZ zip file from source" |
| `csdr acsc2 cache` (`cli_geometry_acsc2.py`) | ArcGIS Hub shapefile download URL | `./cache/geometries/acsc2/0-0-1/raw` | `{target}/acsc2.zip` (downloaded into memory) | "Cache ACSC2 zipped shapefile from source" |
| `csdr cwa cache` (`cli_geometry_cwa.py`) | ArcGIS Hub shapefile download URL | `./cache/geometries/cwa/0-0-1/raw` | `{target}/cwa.zip` | "Cache Coastal Waters Areas zipped shapefile from source" |
| `csdr aus-states cache` (`cli_geometry_aus_states.py`) | ABS STE 2021 GDA2020 zip | req | `{target}/{basename}` | "Cache Australian States zipped shapefile from ABS" |

All four commands take `--overwrite` (default `True`).

#### `csdr convert zip-to-parquet` (`cli_conversion.py`)

The generic geometry conversion step. It:

1. Reads the zip into memory and opens the internal layer with `fiona.io.ZipMemoryFile`.
2. Adds two columns: `csdr-name` (copied from `--name-field`; null or blank values raise, duplicates only print a warning) and `csdr-id` (a time-seeded UUIDv5; see the known issues).
3. Writes `{target}/{layer name with .shp replaced by .parquet}` as GeoParquet, keeping the native CRS.
4. With `--create-pmtiles`, writes a GeoJSON of `csdr-id, csdr-name, geometry`, runs `tippecanoe --force -z 10 --no-simplification-of-shared-nodes --simplification 10 --drop-densest-as-needed --layer data`, and uploads `{target}/{stem}.pmtiles`.

| Option | Default | Notes |
|---|---|---|
| `--source-zip-location` | EEZ example path | Must end in `.zip` |
| `--source-internal-path-name` | EEZ example `.shp` path | Path of the layer inside the zip |
| `--target-location` | example path | Must already contain the run ID: `.../runs/{run_id}` |
| `--name-field` | `SOVEREIGN1` | Source column used for display names. **Pick a column with unique, non-blank values**: the app rejects duplicate names within one run |
| `--geometry-id` | none (derived from the file name) | Used only as the seed for `csdr-id` |
| `--create-pmtiles` | `True` | Needs tippecanoe |
| `--overwrite` | `True` | |

Step (always written, even when the conversion was skipped): "Convert zipped shapefile to GeoParquet[ and PMTiles]".

**Proposed** (in csdr-cloud-spatial PR #171, checked 2026-11-26 at `5f06c59`): `zip-to-parquet` keeps its options and runs on the engine of `vector-to-geoparquet` (below). The zip member may then also be a single-layer GeoPackage or a GeoJSON, and the output is `<member stem>.parquet`, which fixes known issue 8. Other visible changes: the zip is read through pyogrio `/vsizip` from a staged copy instead of `fiona.io.ZipMemoryFile`, an empty source is refused, PMTiles are built from an EPSG:4326 copy, the step records `source_sha256`, and the label names the member kind ("Convert zipped GeoPackage to GeoParquet ..."). For shapefile members the files, paths and label are unchanged, but `geometry` now follows the attribute columns instead of leading them. Zip members must be `.shp`, `.gpkg`, `.geojson` or `.json` entries. As before, it does not repair geometries or write partitions, and it skips the per-feature validity scan of the new engine (`count_invalid=False`). `csdr-id` is still time-seeded (known issue 4).

#### Proposed: `csdr convert vector-to-geoparquet` (`cli_conversion.py`, `vector_convert.py`)

Proposed in csdr-cloud-spatial PR #171, checked 2026-11-26 at `5f06c59`. One vector file becomes either a geometry set (with `csdr-id` and `csdr-name`) or a `geoparquet` dataset that `process-geometry` can measure. The full option semantics are in the PR's [vector-conversion.md](https://github.com/SustainableDevelopmentReform/csdr-cloud-spatial/blob/feat/generic-vector-conversion-and-indicator-registry/docs/vector-conversion.md).

| Option | Default | Notes |
|---|---|---|
| `--source` | req | One file: a shapefile (bare or zipped), `.zip`, `.gpkg`, `.geojson`/`.json` or GeoParquet `.parquet` (`.geoparquet` too, from PR #173). Local path, `s3://` or `https://`. Store URLs are staged to a temporary directory |
| `--target-location` | req | Folder for `<slug>.parquet`, `partition/` and `<slug>.pmtiles` |
| `--target-filename` | source (or member) stem | The slug |
| `--zip-member`, `--layer` | none | Member of a zip, layer of a multi-layer source. Several candidates without a choice are refused |
| `--where` | none | SQL filter applied while reading: OGR SQL for files, SedonaDB SQL for GeoParquet. An empty selection is refused |
| `--keep-columns` | all | Unknown columns are refused |
| `--filter-geometry`, `--clip` | none | Keep only features that intersect the union of another vector file. With `--clip`, also clip them to it |
| `--name-field`, `--geometry-id` | none | Geometry sets: add `csdr-name` and `csdr-id` as `zip-to-parquet` does |
| `--layer-column-value`, `--append` | none | Several sources into one dataset, each with a constant `layer` value. A retried append replaces its own rows |
| `--partition`, `--grid-chunks` | off, `10` | Write `partition/` (layout below) |
| `--create-pmtiles` | **off** (`zip-to-parquet` defaults to on) | Needs tippecanoe |
| `--source-sha256` | none | Declared hash, verified before anything is written. The computed hash is always recorded |
| `--make-valid` | on | Repairs invalid geometries (shapely `make_valid`, structure method) |
| `--overwrite` | on | |

Layout and rules:

- `<slug>.parquet` keeps the source CRS. `partition/<slug>_<lon>_<lat>.parquet` is an EPSG:4326 copy on a centroid grid of `2N x N` cells (`--grid-chunks N`; 10 gives the 18 degree cells that `aca index` writes). This is the `{dataset dir}/partition/` layout that the `geoparquet` branch of `process-geometry` reads. The partitioning is `utils.partition_parquet`, moved from `cli_dataset_aca.py`.
- One partitioned dataset per target folder: partitions of another slug are refused.
- The whole selection is held in memory (geopandas).

Step: "Convert vector source to GeoParquet", with " (partitioned)", " (PMTiles)" or " (partitioned, PMTiles)" appended. Its inputs record the source hash, the filters, the method notes and, whenever partitions are written or rewritten, `grid_chunks`; its outputs the row count, the CRS and the partition count.

### 5.3 Helpers

| Command | Options | Writes | Step |
|---|---|---|---|
| `csdr helpers create-run-id` (`cli_helpers.py`) | none | A UUIDv5 seeded with the current time to **`/tmp/run_id.txt`** (local file). Argo reads it as an output parameter | no |
| `csdr helpers filter-geometries-by-name` (`cli_helpers.py`) | `--source-url` (req), `--target-url` (req), `--name-fields` (default `csdr-name,SOVEREIGN1,SOVEREIGN2`), `--geometry-names` (req, comma-separated; every name must exist) | A filtered GeoParquet at `--target-url`, with **regenerated `csdr-id`s** so that it does not collide with the source run in the database | "Filter geometries by name from source parquet" |
| Proposed: `csdr helpers indicator-families` (`cli_helpers.py`; csdr-cloud-spatial PR #171, checked 2026-11-26 at `5f06c59`) | `--json` | Prints the indicator registry (families, status, exact ids) to stdout. `--json` gives `{"families": [...], "exactIds": [...]}` | no |

### 5.4 Products

#### `csdr products list-geometries-years` (`cli_products.py`)

Reads `dataUrl` from the geometry provenance, loads the geometry Parquet and emits the cartesian product `[{"year": "2020", "id": "<csdr-id>"}, ...]`. This is the fan-out list for an Argo `withParam` loop.

| Option | Default | Notes |
|---|---|---|
| `--geometry-provenance-url` | req | `....parquet.provenance.json` |
| `--years` | req | Comma-separated, e.g. `2020,2024` |
| `--exclude-ids` | none | Comma-separated `csdr-id`s to drop |
| `--out-file` | none (stdout) | Local or `s3://`. The convention is `{bucket}/products/{slug}/{ver}/tmp/geometries-years.json` |

No step.

**Proposed** (in csdr-cloud-spatial PR #171, checked 2026-11-26 at `5f06c59`): `--batch-size N` groups the ids of each year into items of up to N ids, `[{"year": "2020", "ids": "<id1>,<id2>,..."}, ...]`, for `process-geometry --geometry-ids`. Without it the output keeps the per-id shape. See the [batching rule](../30-processing/compute-placement.md#batching-rule-for-fan-out) and the PR's [fan-out-batching.md](https://github.com/SustainableDevelopmentReform/csdr-cloud-spatial/blob/feat/generic-vector-conversion-and-indicator-registry/docs/fan-out-batching.md).

#### `csdr products process-geometry` (`cli_products.py`)

The heavy, per-(geometry, year) step.

1. Validates the indicator keys against `KNOWN_INDICATORS`.
2. Reads the one geometry whose `csdr-id` matches, using SedonaDB (unsigned, `ap-southeast-2`).
3. Splits multipolygons into parts and tiles any part larger than 500,000 km² into 500 km tiles (EPSG:6933).
4. Computes each indicator, branching on the dataset provenance's `dataType`:
   - `stac-geoparquet`: rustac search, then `odc.stac.load`, then masked pixel count times pixel area.
   - `geoparquet`: SedonaDB over `{dataset dir}/partition/` for `sum-*-area`, or the buildings bounding-box index for `count-*`.
   - anything else: raises an error.

| Option | Default | Notes |
|---|---|---|
| `--product-id` | `example-product` | The app's product ID. Always pass it |
| `--run-id` | req | Product run ID. It also appears in `--target-location` |
| `--geometry-provenance-url` | req | |
| `--dataset-provenance-url` | req | |
| `--indicators-to-extract` | req | JSON object `{"<indicator-key>": {"indicator-name": "<band or asset name>", "indicator-value": <number, string, comma-separated string or null>}}`. Each key must be in `KNOWN_INDICATORS` and must equal an indicator ID in the app |
| `--datetime-string-match` | none | Passed to the rustac search as its `datetime` filter (e.g. `2020`). It is also used as the time point when `--datetime` is unset |
| `--datetime` | none | Used **only** for the output path and `timePoint`. You must set at least one of the two datetime options |
| `--target-location` | req | `.../products/{slug}/{ver}/runs/{run_id}` |
| `--geometry-id` | req | A `csdr-id` |
| `--load-kwargs` | `{}` | JSON passed to `odc.stac.load`, e.g. `{"resolution": 100, "crs": "epsg:6933", "chunks": {"x": 4096, "y": 4096}}`. `resolution` is in CRS units |
| `--use-dask` | `False` | Starts an in-process `distributed.Client(**dask-opts)` |
| `--dask-opts` | `{}` | JSON, e.g. `{"n_workers": 2, "threads_per_worker": 4, "memory_limit": "16GB"}`. Values that parse as integers are converted to `int` |
| `--overwrite` | `False` | With `--no-overwrite`, an existing output makes the command exit 0 without recomputing. Retries rely on this |

**Proposed options** (`--geometry-ids` in csdr-cloud-spatial PR #171, checked 2026-11-26 at `5f06c59`; the others in PR #172, checked 2026-11-26 at `c647c38`):

| Option | Default | Notes |
|---|---|---|
| `--geometry-ids` | none | Comma-separated `csdr-id`s processed one after another in one process and one Dask client, one output file each. Give it or `--geometry-id`, which is then no longer required on its own. With `--no-overwrite`, ids whose output exists are skipped before any input is read, so a retried batch resumes |
| `--raster-all-touched/--raster-cell-centre` | all-touched (today's implicit rule) | How the boundary is rasterised. Neither apportions partial cells. Recorded in the command and, for the zonal families, in the output `metadata` |
| `--percentile-method` | `linear` | `linear` (numpy interpolation over the valid values) or `histogram` (midpoint of the fixed-width bin that holds the ceil(q·N)-th valid value) |
| `--percentile-bins`, `--percentile-range` | `1000`, `0,1` | Histogram method only |

Also proposed: step 1 above validates against the indicator registry instead of `KNOWN_INDICATORS` alone (PR #171), and `xarray_calculate_area_m2` decides validity (finite and not the declared `nodata`) **before** the class selection, so a non-NaN nodata value is no longer counted as area when no `indicator-value` is given (PR #172; release note in the PR).

Writes `{target}/{indicator-name | "many-indicators"}/{datetime}/{product-id}-{geometry-id}.json`:

```json
{
  "id": "<uuid5(product_id-geometry_id-geometry_provenance_url-dataset_provenance_url)>",
  "productId": "<product id>",
  "productRunId": "<run id>",
  "geometryOutputId": "<csdr-id>",
  "timePoint": "2020-01-01T00:00:00Z",
  "indicators": {"sum-seagrass-area": 12345.67},
  "metadata": {
    "geometryProvenanceUrl": "...",
    "datasetProvenanceUrl": "...",
    "command": "csdr products process-geometry ..."
  }
}
```

No step. `consolidate` writes a summary step on its behalf.

`KNOWN_INDICATORS` (`cli_products.py`) contains `sum-mangrove-area`, `sum-seagrass-area`, `sum-reef-area`, `count-buildings`, `sum-intertidal-area`, `sum-saltmarsh-area`, `percent-mangrove-area`, `percent-intertidal-area`, `percent-saltmarsh-area` and `percent-seagrass-area`. Keys are dispatched by regex (`csdr/products.py`):

| Pattern | Result |
|---|---|
| `^sum-.*-area$` | Area in m². Raster: pixel count × \|res_x × res_y\|, and should be loaded in EPSG:6933. Vector: `SUM(ST_Area(ST_Transform(geometry, 6933)))` |
| `^count-.*$` | Feature count (buildings layout only) |
| `^percent-.*-area$` | `sum-<x>-area` divided by the total geometry area, × 100. Computed after the sums, so the matching `sum-` key must also be requested |

#### Proposed: indicator registry (`csdr/indicators.py`)

Proposed in csdr-cloud-spatial PR #171 (checked 2026-11-26 at `5f06c59`), with the zonal handlers in PR #172 (checked 2026-11-26 at `c647c38`). `INDICATOR_FAMILIES` holds a regex, a handler, a description and an optional dependency per family. `KNOWN_INDICATORS` stays as a backwards-compatible allow-list, still importable from `csdr.cli_products`. An id is accepted when it matches a family or is in the allow-list, so a new id that follows a family (for example `sum-kelp-area`) needs no code change. Dependent families (`percent-` after `sum-`) run after the family they depend on, whatever the JSON order. `csdr helpers indicator-families` prints the registry. Details are in the PR's [indicator-families.md](https://github.com/SustainableDevelopmentReform/csdr-cloud-spatial/blob/feat/raster-to-stac-and-zonal-statistics/docs/indicator-families.md) and [zonal-statistics.md](https://github.com/SustainableDevelopmentReform/csdr-cloud-spatial/blob/feat/raster-to-stac-and-zonal-statistics/docs/zonal-statistics.md).

| Family | Status | Value |
|---|---|---|
| `sum-<x>-area`, `count-<x>`, `percent-<x>-area` | implemented (#171) | As in the table above |
| `mean-<x>` | implemented (#172) | float64 sum of the valid cells divided by their number |
| `p10-<x>`, `p25-<x>`, `p50-<x>`, `p75-<x>`, `p90-<x>` | implemented (#172) | Percentiles of the valid cells, by `--percentile-method` |
| `valid-fraction-<x>` | implemented (#172) | Valid cells divided by the boundary cells inside the source extent, 0 to 1 |
| `distinct-<x>-count` | implemented (#172) | Distinct values among the valid cells, optionally restricted to `indicator-value` |

At #171's head the zonal rows are only *declared*: their ids validate, but processing refuses them before reading any source.

Rules for the zonal families (PR #172), over `stac-geoparquet` datasets:

- Support is checked over the whole boundary first. No STAC item for any part, or no valid cell anywhere in the boundary, **raises** (`NoValidRasterCellsError` for the latter). A statistic is never reported as 0 or NaN. `sum-<x>-area` keeps returning 0.0 with a warning, so a run that requests both fails on an uncovered boundary.
- Valid cells are boundary cells whose value is finite and not the band's nodata value. NaN, +inf and -inf never count; a real zero does. `sum-<x>-area` uses the same rule.
- Only `distinct-<x>-count` accepts `indicator-value`. The other zonal families refuse it.
- A multipolygon, or a geometry tiled for size, is measured as the union of its parts, in one pass per band.
- The per-geometry output `metadata` gains `rasterCellRule`, `zonalCellCounts` (`{<band>: {boundaryCells, validCells[, histogramClippedCells], extentSource}}`), `percentileMethod` and, for the histogram method, `percentileBins` and `percentileRange`. These survive `consolidate`. PR #172 also makes `parse_outputs` skip null and NaN values instead of posting them, and post a row's **method** metadata with its output. The three run-level keys every row carries (`command`, `geometryProvenanceUrl`, `datasetProvenanceUrl`; `RUN_LEVEL_METADATA_KEYS` in `csdr/products.py`) are left out, because the product run's provenance already holds them, and `metadata` is omitted when nothing else remains. Existing products therefore post exactly the body they post today.

#### `csdr products consolidate` (`cli_products.py`)

1. Lists every `*.json` file under `{location}/{indicator-name}/`, skipping `*.provenance.json`.
2. Checks that each file's `productId`, `geometryProvenanceUrl` and `datasetProvenanceUrl` match the arguments.
3. Writes `{location}/{indicator-name}/{product-id}.parquet`. The `indicators` and `metadata` fields become struct columns.

| Option | Default | Notes |
|---|---|---|
| `--product-id` | `example-product` | Always pass it |
| `--location` | `./cache/products/gmw-v3-eez/0-0-1/runs/test-product-run-id` | The run folder |
| `--geometry-provenance-url` | req | Must equal the value used in `process-geometry` |
| `--dataset-provenance-url` | req | Must equal the value used in `process-geometry` |
| `--indicator-name` | `asset` | **Must match the folder name** that `process-geometry` used: the `indicator-name`, or `many-indicators` |
| `--overwrite` | `True` | |

Steps, two of them:

- "Process N geometries for M years to compute indicators". It is attributed to `process_geometry`, and its command is templated with `{geometry_id}` and `{datetime}` placeholders.
- "Consolidate per-geometry-and-year results into a single product parquet".

**Proposed** changes to `consolidate`: it templates only the geometry id values in the recorded fan-out command, as `--geometry-ids {geometry_ids}` for batches (csdr-cloud-spatial PR #171, checked 2026-11-26 at `5f06c59`). It skips `*.method.json` files and, for `vector-aggregate` outputs, labels the summary step "Aggregate vector features for N geometries ..." (PR #173, checked 2026-11-26 at `b1ce337`). The division by `len(years)` (known issue 7) is unchanged.

#### Proposed: `csdr products vector-aggregate` (`cli_products.py`, `vector_aggregate.py`)

Proposed in csdr-cloud-spatial PR #173, checked 2026-11-26 at `b1ce337`. It applies declared counting rules to a partitioned vector dataset, per boundary. The dataset must be `geoparquet` with the `partition/` layout, for example from `vector-to-geoparquet --partition`. Outputs use the `process-geometry` format (`<dir>/<timePoint>/<productId>-<geometry id>.json`, where `<dir>` is the indicator id or `many-indicators`), so `consolidate` and `provenance product` work unchanged. Full definitions are in the PR's [vector-aggregate.md](https://github.com/SustainableDevelopmentReform/csdr-cloud-spatial/blob/feat/vector-aggregate-and-prepared-values/docs/vector-aggregate.md).

| Option | Notes |
|---|---|
| `--spec` | Version 1 specification JSON (below), local path or store URL |
| `--run-id` | Must equal the specification's `productRunId` |
| `--target-location` | The run folder, as for `process-geometry` |
| `--dataset-provenance-url`, `--geometry-provenance-url` | Required, as for `process-geometry`. `consolidate` compares them |
| `--geometry-id`, `--geometry-ids`, `--all-geometries` | Exactly one. A batch runs in one process. `--all-geometries` iterates the geometries Parquet (local runs) |
| `--offline` | Skip catalogue reads. Outputs are marked `not-verified` |
| `--overwrite` | Default **off**: finished geometries are skipped, so a retried batch resumes. A target whose `.method.json` records another specification or other inputs is refused unless `--overwrite` is given, even on a resume where every requested output already exists |

Specification version 1 (the field set is exact; unknown fields are refused):

| Part | Values |
|---|---|
| Identity | `version: 1`, `productId`, `productRunId`, `datasetRunId`, `geometriesRunId`, `timePoint`, `sourceDate` |
| Declarations | `evidenceClass` (`observed`, `observed_register`, `linked`, `modelled`), `caveat`, `countingRule`, copied into every output |
| `areaCrs` | Allow-list `AREA_CRS`: `EPSG:3577` or `EPSG:6933`. All predicates and areas are computed in this CRS |
| `overlapPolicy` | `union` (default: overlapping features count once) or `sum-features` (each feature's clipped area is summed) |
| `classification` | `{column, values}` or `null` |
| `measures` | 1 to 1000 entries `{indicatorId, measure, class?, attribute?, relation?}`. `measure`: `area-m2`, `area-ha` (only when the catalogue unit is ha), `count`, `sum-attribute` (whole-feature values, never apportioned), `distinct-attribute`. `relation`: `intersects` (default, and the only one for area measures), `within` (alias `contains`), `centroid-within`, `representative-point-within`, `covers-boundary` |

Area is the **clipped** intersection (`ST_Intersection`), unlike the `geoparquet` area path of `process-geometry` (known issue 6). A known source with no qualifying features gives `0`. Indicator ids come from the specification (letters, digits, `.`, `_`, `-`), not from the registry, and are checked against the catalogue unless `--offline` is given.

Other behaviour:

- Catalogue checks run before and after the calculation, through the read-only reader `csdr/catalogue.py` with the transport rules of PR #169: the product, dataset run and geometries run form one chain, the product run is fresh, and indicator units fit the measures.
- Each output's `metadata.vectorAggregate` carries the counting rule, the specification digest, the area CRS, feature counts and per-measure definitions. The run folder gets a deterministic `<dir>/<productId>.method.json`.
- The source is opened through `csdr/parquet_source.py`: a local folder in place, and an `s3://.../partition/` prefix in place, unsigned, with the region from `AWS_REGION` or `AWS_DEFAULT_REGION`. Partitions in a private bucket therefore need a local copy.

No step: the command fans out, and `consolidate` writes the summary step.

#### Proposed: `csdr products prepare-precomputed` and `csdr products bind-regions` (`precomputed.py`)

Proposed in csdr-cloud-spatial PR #173, checked 2026-11-26 at `b1ce337`. These register values that were computed elsewhere; nothing is recalculated. The full rules are in the PR's [precomputed-products.md](https://github.com/SustainableDevelopmentReform/csdr-cloud-spatial/blob/feat/vector-aggregate-and-prepared-values/docs/precomputed-products.md).

| Command | Options | Writes | Step |
|---|---|---|---|
| `prepare-precomputed` | `--source` (local JSON, or Parquet with `--source-format parquet`), `--spec` (bindings), `--output` (a new local folder), `--key-column`, `--offline` | `product.parquet` and `method.json` in `--output`. Never overwrites | no |
| `bind-regions` | `--geometries-run-id` (req), `--key-column`, `--key-source` (`metadata`, `name` or `csdr-id`), `--key-template`, `--offline-geometries-url`, `--out-file` | A bindings template with one binding per geometry output. Every other field is a `{{...}}` placeholder, which `prepare-precomputed` refuses until it is filled in | no |

Bindings are JSON Pointers into the pinned source (`/rows/<key>/<column>` for Parquet with `--key-column`). The dataset run must declare the source with `csdr provenance dataset --provenance-extra '{"precomputedSource": {"version": 1, "sourceSha256": "<64 hex>", "role": "<role>"}}'` (section 5.5). Units, parents, boundary membership and organisation are checked against the catalogue unless `--offline` is given. Registration then uses the existing `provenance product` path.

### 5.5 Provenance (writes files, and registers in the app)

All three commands:

- Build the provenance dictionary (see [section 7](#7-provenance-json)).
- Write `{data file}.provenance.json` **next to the data file**, in the same store. If the file exists and `--no-overwrite` is set, it is not rewritten, but the database POST still happens.
- POST to the app when `--post-to-database` is set.
- Clear `/tmp/provenance-steps/` at the end.

For `--workflow-dag`, if it is omitted the command reads the local step files.

**Proposed passthrough options** (csdr-cloud-spatial PR #171, checked 2026-11-26 at `5f06c59`; details in the PR's [provenance-passthrough.md](https://github.com/SustainableDevelopmentReform/csdr-cloud-spatial/blob/feat/generic-vector-conversion-and-indicator-registry/docs/provenance-passthrough.md)):

| Option | Commands | Written as |
|---|---|---|
| `--source-sha256 <64 hex>` | dataset, geometry | `sourceSha256` (lower case) |
| `--source-version-id <id>` | dataset, geometry | `sourceVersionId`, for example an S3 VersionId or a release tag |
| `--provenance-extra '<json object>'` | dataset, geometry, product | Each key, merged at the top level |

- All three are optional and absent unless given. Invalid input is refused before any file is written.
- The values go into the provenance file and `provenanceJson`, and are removed from the top-level run body, like the `workflowTemplate*` fields of PR #169. The app's run schemas therefore need not know them.
- `--provenance-extra` may not use a reserved key (`RESERVED_PROVENANCE_KEYS` in `csdr/provenance.py`): any field of section 7.1, `provenanceJson`, `sourceSha256`, `sourceVersionId`, `datasetId`, `geometriesId`, `productId` and the `workflowTemplate*` fields.

#### `csdr provenance dataset` (`cli_provenance.py`)

| Option | Default | Notes |
|---|---|---|
| `--id` | req | The app's **dataset** ID (not a run ID) |
| `--dataset-url` | req | The index file, e.g. `.../dep_s2_seagrass.parquet` |
| `--dataset-type` | `not-set` | Must be `stac-geoparquet`, `geoparquet` or `parquet`. The default always fails validation, so treat this option as required |
| `--pmtiles-url` | none | Becomes `dataPmtilesUrl` |
| `--source-metadata-url` | req | |
| `--source-url` | none | **Silently dropped** (see the known issues) |
| `--overwrite` | `False` | Overwrite the provenance file |
| `--post-to-database` | `False` | `POST /api/v0/dataset-run` |
| `--workflow-dag` | none | JSON array of step objects |
| `--workflow-dag-simple` | none | JSON object (see [section 7.3](#73-workflowdagsimple)) |

The dataset run ID is generated by the database. It is only **logged** (`dataset_run_id: <uuid>` on stderr) and is not written to the provenance file.

#### `csdr provenance geometry` (`cli_provenance.py`)

| Option | Default | Notes |
|---|---|---|
| `--id` | req | The app's **geometries** ID |
| `--run-id` | none | Geometries run ID. It becomes both `geometriesRunId` in the file and the database primary key. If it is omitted, the database generates one and the file gets `geometriesRunId: null` |
| `--geometry-url` | req | `.../runs/{run_id}/{layer}.parquet` |
| `--geometry-type` | `not-set` | Must be `geoparquet` (the only value the app accepts for geometries runs) |
| `--pmtiles-url` | none | Becomes `dataPmtilesUrl`. **The app rejects it with 422 unless it resolves to an allowed `https` origin**, so omit it for local-disk data |
| `--source-metadata-url` | req | |
| `--source-url` | none | Silently dropped |
| `--overwrite` | `False` | |
| `--post-to-database` | `False` | `POST /api/v0/geometries-run` |
| `--workflow-dag`, `--workflow-dag-simple` | none | As for datasets |
| `--post-geometry-outputs` | `False` | Then POSTs one geometry output per feature |
| `--post-geometry-in-bulk` | `True` | `POST /api/v0/geometry-output/bulk` in batches. `--no-post-geometry-in-bulk` posts one request per feature to `/geometry-output` |
| `--batch-size` | `50` | Features per bulk request |

#### `csdr provenance product` (`cli_provenance.py`)

| Option | Default | Notes |
|---|---|---|
| `--product-url` | req | The consolidated `.../{indicator-name}/{product-id}.parquet` |
| `--product-id` | req | The app's product ID |
| `--run-id` | none | Product run ID. It becomes `productRunId` and the database primary key. Pass the same value used in `process-geometry` |
| `--dataset-run-id` | req | From the dataset provenance step (copied by hand or by the orchestrator) |
| `--geometries-run-id` | req | |
| `--workflow-dag`, `--workflow-dag-simple` | none | |
| `--post-to-database` | `False` | `POST /api/v0/product-run`, then one `POST /api/v0/product-output/bulk` per (indicator, timePoint) |
| `--overwrite` | `False` | |

`dataType` is always `parquet`.

### 5.6 Proposed: `csdr convert raster-to-stac` (`cli_conversion.py`, `raster_stac.py`)

Proposed in csdr-cloud-spatial PR #172, checked 2026-11-26 at `c647c38`. One band of a GeoTIFF becomes COGs with one STAC item each, plus a STAC collection. The existing `csdr stac index` then writes the `stac-geoparquet` index that `process-geometry` reads. The full option semantics are in the PR's [raster-to-stac.md](https://github.com/SustainableDevelopmentReform/csdr-cloud-spatial/blob/feat/raster-to-stac-and-zonal-statistics/docs/raster-to-stac.md).

**The raster is never warped.** The COGs keep the source CRS, resolution, pixel grid, data type and nodata, so an area is a count of native cells times the native cell area. Only the optional display copy may be reprojected, and it is never a measurement input.

| Option | Default | Notes |
|---|---|---|
| `--source` | req | One `.tif` or `.tiff`: local, `s3://` or `https://`. Store URLs are staged to local disk and hashed |
| `--target-location` | req | Folder for `cogs/`, `items/` and `collection.json`. Local paths are made absolute so STAC hrefs resolve |
| `--asset-name` | req | The STAC asset key, which is the `indicator-name` of the product's indicators |
| `--datetime` | req | ISO date or datetime for every item. One run per epoch |
| `--collection`, `--target-filename`, `--band` | the slug, the source stem, `1` | A second run into the same target with the same collection extends it |
| `--tile-size` or `--tile-degrees` | one item | Tiles aligned to the source pixel grid. All-nodata tiles are skipped and counted |
| `--classification-table`, `--class-value-column`, `--class-name-column`, `--class-extra-columns` | none | A `.dbf`, `.csv`, `.json` or GDAL `.aux.xml` table that becomes `classification:classes`. It describes the classes; it does not select them. Products still select with `indicator-value` |
| `--display-copy`, `--display-crs`, `--display-resolution`, `--display-resampling` | none | One coarser COG for map display |
| `--nodata` | the source value | Sets or replaces nodata, recorded as a method note |
| `--source-sha256` | none | Verified before anything is written. The computed hash is always recorded |
| `--item-properties`, `--overview-resampling`, `--num-threads` | none, by data type, `ALL_CPUS` | |
| `--overwrite` | on | Removes this slug's items and COGs from an earlier tiling. `--no-overwrite` resumes an interrupted run |

Outputs:

```text
{target}/cogs/<slug>_<row>_<col>.tif     one COG per tile with data (DEFLATE, 512 blocks, overviews)
{target}/items/<slug>_<row>_<col>.json   one STAC 1.1 item per COG (proj, raster:bands, classification:classes)
{target}/collection.json
{display}/<slug>_display.tif             optional display copy
```

Step: "Convert raster band to N COGs indexed by STAC items". Then index every `items/*.json` with `csdr stac index --source-stac-items ...` and register the index with `csdr provenance dataset --dataset-type stac-geoparquet`, passing the step's hash as `--source-sha256` (section 5.5).

## 6. Storage layout convention

This layout is a **convention**. It is enforced by the arguments in the Makefile and the Argo templates, not by the code. The version segment is a dashed semver, e.g. `0-0-1`.

```text
{root}/datasets/{dataset-slug}/{ver}/raw/{source}.zip                       # cache (gmw), pre-staged (aca)
{root}/datasets/{dataset-slug}/{ver}/data/...                               # extract output (COGs + STAC items, or unzipped vectors)
{root}/datasets/{dataset-slug}/{ver}/{index}.parquet                        # index output
{root}/datasets/{dataset-slug}/{ver}/{index}.parquet.provenance.json        # no run ID for datasets
{root}/datasets/{dataset-slug}/{ver}/partition/*.parquet, {index}.pmtiles   # vector datasets (aca)

{root}/geometries/{geom-slug}/{ver}/raw/{file}.zip                          # no run ID
{root}/geometries/{geom-slug}/{ver}/runs/{run_id}/{layer}.parquet
{root}/geometries/{geom-slug}/{ver}/runs/{run_id}/{layer}.pmtiles
{root}/geometries/{geom-slug}/{ver}/runs/{run_id}/{layer}.parquet.provenance.json

{root}/products/{product-slug}/{ver}/tmp/geometries-years.json
{root}/products/{product-slug}/{ver}/runs/{run_id}/{indicator-name}/{datetime}/{product-id}-{geometry-id}.json
{root}/products/{product-slug}/{ver}/runs/{run_id}/{indicator-name}/{product-id}.parquet
{root}/products/{product-slug}/{ver}/runs/{run_id}/{indicator-name}/{product-id}.parquet.provenance.json
```

`{root}` is `s3://<data-bucket>` in the cloud. In the reference deployment it is `s3://csdr-public-dev`. For local runs it is `./cache`.

Datasets have no run folder. Re-running a dataset workflow overwrites the same files, and each `--post-to-database` creates a new dataset run record that points to them.

## 7. Provenance JSON

### 7.1 Top-level fields

The dictionary is built by `get_provenance()` (`csdr/provenance.py`) and written as `{data file name}.provenance.json`.

| Field | Type | Written for | Source |
|---|---|---|---|
| `id` | string | all | `--id` or `--product-id`: the **parent** dataset, geometries or product ID, not the run ID |
| `dataType` | string | all | `--dataset-type`, `--geometry-type`, or `parquet` for products. Allowed values: `stac-geoparquet`, `geoparquet`, `parquet` |
| `dataEtag` | string | all | `store.head(file).e_tag` with the quotes stripped. Multipart S3 uploads produce `<md5>-<parts>` |
| `dataSize` | integer | all | Bytes |
| `dataUrl` | string | all | The `--*-url` argument, verbatim |
| `description` | string | all | Always `""`. There is no option for it |
| `imageCode` | string | all | `IMAGE_REPO` |
| `imageTag` | string | all | `IMAGE_TAG` |
| `provenanceUrl` | string | all | `{store url}/{file}.provenance.json`. Lower-cased directory part. For local files it is the absolute path without `file://` |
| `provenanceUpdated` | string | all | `datetime.now(UTC).isoformat() + "Z"`, e.g. `2026-07-16T00:23:15.585482+00:00Z` (malformed; see the known issues) |
| `workflowDag` | array or null | all | `--workflow-dag`, otherwise the local step files |
| `workflowDagSimple` | object or null | all | `--workflow-dag-simple` |
| `dataPmtilesUrl` | string | dataset, geometry (optional) | `--pmtiles-url` |
| `geometriesRunId` | string or null | geometry, product | Geometry: `--run-id`. Product: `--geometries-run-id` |
| `datasetRunId` | string | product | `--dataset-run-id` |
| `productRunId` | string | product (if `--run-id` is given) | `--run-id` |
| `sourceMetadataUrl` | string | dataset, geometry | `--source-metadata-url` |
| `sourceUrl` | string | never in practice | Bug: see the known issues |

There is no separate git commit field. The commit is part of `imageCode` (`.../tree/<sha>/`) and the build is part of `imageTag`.

Inputs are referenced by URL and run ID, not by content hash:

- A product provenance carries `datasetRunId` and `geometriesRunId`.
- Every per-geometry product JSON carries `geometryProvenanceUrl` and `datasetProvenanceUrl`.
- Each workflow step records its CLI inputs and outputs.

**Proposed** (in csdr-cloud-spatial PR #171, checked 2026-11-26 at `5f06c59`): optional `sourceSha256` and `sourceVersionId` (dataset and geometry) and any keys declared with `--provenance-extra` (all three kinds), at the top level of the file and of `provenanceJson`, never in the run body ([section 5.5](#55-provenance-writes-files-and-registers-in-the-app)). `convert vector-to-geoparquet` and `convert raster-to-stac` (PR #172) record the computed SHA-256 of their source in the step's `inputs.source_sha256`, so a source can then be identified by content hash. PR #169 adds `workflowTemplateUrl`, `workflowTemplateKind`, `workflowTemplateName` and `workflowTemplateDigest` in the same way.

**Known issue:** the files in `tests/data/*.provenance.json` use an older snake_case schema (`uuid`, `data_size`, `image_code`, ...) and do not match the current output. Use [examples/provenance](../../examples/provenance/README.md) instead.

### 7.2 `workflowDag` step object

`write_step()` (`csdr/provenance.py`) writes one file per step to `/tmp/provenance-steps/step-NNNN.json`. `order` is the number of step files already in that directory.

| Field | Type | Meaning |
|---|---|---|
| `label` | string | Human-readable step name |
| `command` | string | `csdr` followed by `sys.argv[1:]` joined with spaces (quotes are lost). Summary steps carry a templated command |
| `inputs` | object | Selected CLI inputs (URLs, names) |
| `outputs` | object | Output URLs or counts |
| `completed_at` | string | `isoformat() + "Z"` (same malformed format) |
| `source.file` | string | Absolute path of the Python file, e.g. `/code/csdr/cli_products.py` inside the image |
| `source.line` | integer | **First line of the function** (`co_firstlineno`), not the call site |
| `source.function` | string | Python function name |
| `source.github` | string | `IMAGE_REPO` with `/tree/` replaced by `/blob/`, plus `csdr/<file>#L<line>` |
| `order` | integer | 0-based position within this pod's or this machine's step directory |

Step files live on the **local filesystem of the process**:

- **Laptop or VM, one shell:** steps accumulate in `/tmp/provenance-steps/` and the next `provenance` command collects them and clears the directory. Delete stale steps before you start (`rm -rf /tmp/provenance-steps`). Otherwise steps from an earlier, aborted run end up in the next provenance file.
- **Argo:** every pod has its own `/tmp`. Expose each step file as an output parameter and pass them to the provenance step as a JSON array with `--workflow-dag '[<step>, <step>, ...]'`. As a consequence, `order` is `0` for every single-step pod. See [workflow-templates.md](../30-processing/workflow-templates.md).

### 7.3 `workflowDagSimple`

This is a free-form object rendered by the app's provenance UI. The Makefile and the reference runs use these keys:

| Key | Datasets and geometries | Products |
|---|---|---|
| `description` | string | string |
| `inputs` | array of strings | array of `{description, type: "dataset" or "geometry", run_id}` |
| `methods` | array of strings | array of strings |
| `outputs` | array of strings | array of strings |
| `indicators` | absent | array of `{description, indicator_id, product_run_id}` |

### 7.4 Real example

This is the dataset provenance file of the reference deployment's Global Seagrass dataset, trimmed. The full files, and a product example, are in [examples/provenance](../../examples/provenance/README.md).

```json
{
  "id": "bdd55294-dfd2-45b2-b963-a14a028e44ef",
  "dataType": "stac-geoparquet",
  "dataEtag": "7b3601295b7abab17b68e9a917ed9661",
  "dataSize": 20736,
  "dataUrl": "s3://csdr-public-dev/datasets/seagrass-global/0-0-1/seagrass-global.parquet",
  "description": "",
  "imageCode": "https://github.com/SustainableDevelopmentReform/csdr-cloud-spatial/tree/ae898ed92fd21717c2fc6135a89ce8ace8222850/",
  "imageTag": "<account-id>.dkr.ecr.<region>.amazonaws.com/csdr/csdr-cloud-spatial:0.0.0-504-gae898ed",
  "provenanceUrl": "s3://csdr-public-dev/datasets/seagrass-global/0-0-1/seagrass-global.parquet.provenance.json",
  "provenanceUpdated": "2026-07-16T00:23:15.585482+00:00Z",
  "workflowDag": [
    {
      "label": "Index 2 Global 10-meter Seagrass STAC items into a single parquet file",
      "command": "csdr stac index --source-stac-items <item-1>.json,<item-2>.json --target-location s3://csdr-public-dev/datasets/seagrass-global/0-0-1 --target-filename seagrass-global --asset-name global_seagrass --dataset-name Global 10-meter Seagrass --overwrite",
      "inputs": {"source_stac_items": ["<item-1>.json", "<item-2>.json"], "asset_name": "global_seagrass"},
      "outputs": {"target_file": "s3://csdr-public-dev/datasets/seagrass-global/0-0-1/seagrass-global.parquet"},
      "completed_at": "2026-07-16T00:22:59.875494+00:00Z",
      "source": {
        "file": "/code/csdr/cli_dataset_stac.py",
        "line": 96,
        "function": "index_stac",
        "github": "https://github.com/SustainableDevelopmentReform/csdr-cloud-spatial/blob/ae898ed92fd21717c2fc6135a89ce8ace8222850/csdr/cli_dataset_stac.py#L96"
      },
      "order": 0
    }
  ],
  "workflowDagSimple": {
    "description": "Prepare the Global 10-meter Seagrass dataset (2019-2020 and 2023-2024 mosaics) at 10m resolution.",
    "inputs": ["Global Seagrass STAC items (two multi-year mosaics)"],
    "methods": ["Index STAC items to STAC-Geoparquet"],
    "outputs": ["STAC-Geoparquet on AWS S3"]
  },
  "sourceMetadataUrl": "https://zenodo.org/records/18612240"
}
```

## 8. Compute profile

The decision rules for laptop, VM and cluster placement are in [compute-placement.md](../30-processing/compute-placement.md). This table records what each command costs.

| Command | Profile | Evidence |
|---|---|---|
| `products process-geometry` with `stac-geoparquet` (raster) | **Heavy**: CPU, memory, network | `odc.stac.load(..., chunks={})` always builds Dask arrays, and the work happens at `.values`. It uses Dask's threaded scheduler unless `--use-dask` starts an in-process `distributed.Client`. Geometries over 500,000 km² are tiled. An assert stops loads whose x dimension exceeds 1,000,000 pixels. One invocation per geometry × year, which gives a large fan-out. The Makefile comments call out OOM risk |
| `products process-geometry` with `geoparquet` (vector) | Moderate, network-bound | SedonaDB over partitions. The buildings path reads every intersecting remote Parquet file sequentially |
| `gmw extract` | **Heavy** memory | The whole zip is held in memory, plus COG re-encoding |
| `aca extract` | **Heavy** memory and network | Each regional zip is read fully into memory. The code notes one region is about 11.8 GB unzipped |
| `aca index` | Moderate to heavy memory | All GeoPackages are merged in memory, then tippecanoe and partitioning |
| `convert zip-to-parquet` | Moderate | The zip is read into memory, then GeoParquet and tippecanoe |
| `buildings index` | Network-bound, light memory | Thousands of Parquet footer reads, 32 at a time |
| `gmw cache`, `eez`/`acsc2`/`cwa`/`aus-states cache` | Network I/O | Plain copies. Some download fully into memory |
| `seagrass index`, `ace index`, `stac index`, `gmw index` | Light | STAC API paging or JSON reads, then one Parquet write |
| `products list-geometries-years` | Trivial | Reads one Parquet file |
| `products consolidate` | Light, latency-bound | Sequential GETs of geometries × years JSON files |
| `provenance dataset`, `provenance product` | Trivial | One HEAD, one write, and a few POSTs (product: one per indicator × timePoint) |
| `provenance geometry --post-geometry-outputs` | Light to moderate | WKB plus base64 per feature. POSTs of 50 features each can be large for complex polygons |
| `helpers *`, `version` | Trivial | |
| Proposed: `convert vector-to-geoparquet` (PR #171) | Moderate, single step | The whole selection is held in memory (geopandas); `--where` and `--keep-columns` reduce it. Store URL sources are staged to temporary disk. tippecanoe for PMTiles |
| Proposed: `convert raster-to-stac` (PR #172) | I/O-bound, windowed | Each tile is copied from a windowed VRT by GDAL's COG driver, so no tile and no raster is held in memory. Memory is bounded by `GDAL_CACHEMAX` and one 16 M-cell strip of the all-nodata check. A store URL source is staged to local disk (one copy). Compression uses all cores by default |
| Proposed: `products process-geometry` with zonal families (PR #172) | **Heavy**, as the raster path | Each geometry part holds a dense in-memory boolean array over the loaded grid, 1 byte per cell: the boundary mask (`raster_boundary_mask` in `csdr/utils.py`), combined in place with the extent mask when the sources do not cover the grid. The linear percentile method also keeps every valid value (8 bytes per cell); the histogram method keeps only its bins. A huge single geometry at fine resolution therefore needs large memory, even though parts over 500,000 km² are still tiled into 500 km tiles |
| Proposed: `products vector-aggregate` (PR #173) | Moderate, network-bound, per boundary | SedonaDB per boundary over the partition prefix, like the `geoparquet` area path. The candidate features of one boundary are held in memory. Batched with `--geometry-ids` |
| Proposed: `products prepare-precomputed`, `products bind-regions` (PR #173), `helpers indicator-families` (PR #171) | Light | Local files of up to 32 MiB and a few catalogue `GET`s |

Rows marked Proposed were checked on 2026-11-26 at the pull request heads listed in [section 14](#14-proposed-changes-in-open-pull-requests-checked-2026-11-26).

Only `process-geometry` uses Dask. The ingestion commands use asyncio and obstore concurrency (semaphores of 16 to 1000).

## 9. Registering results in the app

### 9.1 Transport

`csdr/app_integration.py`:

- Sends `POST {CSDR_API_HOSTNAME}/api/v0/...` with the headers `x-api-key: $CSDR_API_KEY` and `Content-Type: application/json`.
- Uses `requests.post` with **no timeout and no retry**.
- On an error status the CLI logs the response JSON and re-raises, so the process exits non-zero.

### 9.2 Endpoints and body transforms

| Toolkit call | Endpoint | Body |
|---|---|---|
| `provenance dataset --post-to-database` | `POST /api/v0/dataset-run` | The provenance with `id` renamed to `datasetId`. The run ID is always assigned by the database |
| `provenance geometry --post-to-database` | `POST /api/v0/geometries-run` | `id` renamed to `geometriesId`. `geometriesRunId` becomes `id` if it is set |
| `provenance product --post-to-database` | `POST /api/v0/product-run` | `id` renamed to `productId`. `productRunId` becomes `id` if it is set |
| `--post-geometry-outputs` (bulk) | `POST /api/v0/geometry-output/bulk` | `{"geometriesRunId", "outputs": [{"id": csdr-id, "name": csdr-name, "description", "metadata", "properties": {all columns}, "geometry": {"wkb": base64(WKB, SRID 4326)}}]}`. Geometries are reprojected to EPSG:4326. Only Polygon and MultiPolygon are allowed. Null geometries are skipped with a warning |
| `--no-post-geometry-in-bulk` | `POST /api/v0/geometry-output` | One output plus `geometriesRunId` per request |
| `provenance product --post-to-database` | `POST /api/v0/product-output/bulk` | `{"productRunId", "timePoint", "indicatorId": <indicator key>, "outputs": [{"geometryOutputId", "value"}]}`, one request per (indicator, timePoint) with all geometries and no batching |

For the three run POSTs, the request body is the provenance minus `sourceUrl`, `sourceMetadataUrl` and `provenanceUpdated`, plus `provenanceJson`, which holds the full dictionary **after the renames**. So the `provenanceJson` stored in the database differs from the file in S3: for example, it has `datasetId` instead of `id`. The run ID is read from `response.json()["data"]["id"]`.

### 9.3 Order of operations

1. **Before processing:** create the dataset, geometries, product and indicator records in the app. Indicator IDs must equal the `KNOWN_INDICATORS` keys you use.
2. Processing commands write files only.
3. `provenance dataset --post-to-database` creates a dataset run. Capture its ID from stderr (`dataset_run_id: <uuid>`) or from `GET /api/v0/dataset/{id}/runs`.
4. `provenance geometry --run-id R --post-to-database --post-geometry-outputs` creates the geometries run `R`, then posts ceil(N/50) bulk batches of geometry outputs.
5. `provenance product --run-id P --dataset-run-id D --geometries-run-id R --post-to-database` creates the product run `P`, then posts the product outputs.
6. **After registration:** make the follow-up API calls in [section 9.4](#94-what-the-toolkit-does-not-do).

The app checks several things on the way in. Product runs must reference runs that belong to the product's own dataset and geometries. Product outputs must reference geometry outputs of that geometries run. Writes need an `org_admin` key owner in the resource's organisation. See [running-a-workflow.md](../30-processing/running-a-workflow.md#troubleshooting).

**Registration is not idempotent:**

- Every dataset POST creates a new run.
- Re-posting an existing geometries or product run ID fails with a primary-key error, which the app returns as a 500.
- Re-posting geometry or product outputs hits unique constraints.
- A partial failure leaves the records that were already created. Delete them with `DELETE /api/v0/{dataset,geometries,product}-run/{id}` before retrying, or retry under a new run ID. A main run cannot be deleted.

### 9.4 What the toolkit does not do

Make these calls yourself, through the API or the UI, after registration:

| Action | API call | Why it matters |
|---|---|---|
| Set the main run | `POST /api/v0/dataset-run/{id}/set-as-main-run`, `POST /api/v0/geometries-run/{id}/set-as-main-run`, `POST /api/v0/product-run/{id}/set-as-main-run` | Without a main run there is no "latest" version and no data-library bounds search, and the product cannot be made public |
| Refresh the product summary | `POST /api/v0/product-run/{id}/refresh-summary` | Summaries are not maintained automatically. Charts, listings and the public-visibility gate depend on them |
| Change visibility | `PATCH /api/v0/{dataset,geometries,product}/{id}/visibility` and `PATCH /api/v0/indicator/measured/{id}/visibility` with `{"visibility": "private" or "public" or "global"}` | Everything is `private` by default |
| Set dataset bounds (optional) | `PATCH /api/v0/dataset-run/{id}` with `bounds` | The toolkit does not send `bounds`. The data library's bounds filter for datasets uses the main run's bounds |

Exact commands are in [running-a-workflow.md](../30-processing/running-a-workflow.md). The API contract is in [api-and-data-contract.md](../40-app-customisation/api-and-data-contract.md).

## 10. Docker image

### 10.1 Build (`Dockerfile`)

- Base image `ghcr.io/osgeo/gdal:ubuntu-small-3.10.3`.
- Installs build tools, the AWS CLI v2 (**x86_64 installer hard-coded**), tippecanoe built from source (`felt/tippecanoe`) and `uv`. Makes `/bin/sh` bash.
- `WORKDIR /code`, then `COPY . .`. `.git` is included because hatch-vcs needs it.
- `uv sync --no-dev`, or `uv sync` with `--build-arg DEV=true`.
- `PATH=/code/.venv/bin:$PATH`. Smoke test `csdr --help`.
- Build arguments become environment variables that make provenance self-describing:

| Build arg | Default | Becomes |
|---|---|---|
| `DOCKER_IMAGE` | `unknown` | `IMAGE_TAG` |
| `COMMIT` | `unknown` | `COMMIT`, and `IMAGE_REPO=https://github.com/SustainableDevelopmentReform/csdr-cloud-spatial/tree/$COMMIT/` |
| `DEV` | `false` | Whether dev dependencies are installed |

A plain local build leaves both values as `unknown`, so every provenance command and every `write_step` fails. Build like this:

```bash
docker buildx build . --platform linux/amd64 \
  --build-arg COMMIT="$(git rev-parse HEAD)" \
  --build-arg DOCKER_IMAGE="csdr-cloud-spatial:local-$(git rev-parse --short HEAD)" \
  --tag "csdr-cloud-spatial:local-$(git rev-parse --short HEAD)"
```

`--platform linux/amd64` is needed on Apple Silicon because of the x86_64 AWS CLI installer.

### 10.2 Invocation

The image has **no `ENTRYPOINT` and no `CMD`**. Run the CLI directly. It is on `PATH`, and the Makefile is in `/code`:

```bash
docker run --rm \
  -e AWS_ACCESS_KEY_ID -e AWS_SECRET_ACCESS_KEY -e AWS_SESSION_TOKEN -e AWS_DEFAULT_REGION \
  -e CSDR_API_HOSTNAME -e CSDR_API_KEY \
  csdr-cloud-spatial:local-<sha> csdr products list-geometries-years --help
```

Do not override `IMAGE_REPO` or `IMAGE_TAG` at run time. They are baked in at build time so that they describe the image.

In Argo, each template step runs `csdr <group> <command> ...` directly in this image, for example as `command: [csdr]` with `args: [<group>, <command>, ...]`. `sh -c "make <target>"` also works, because the Makefile is in `/code`. Only provenance steps need `CSDR_API_HOSTNAME` and `CSDR_API_KEY`, from a Kubernetes secret. AWS access comes from the workflow service account (IRSA). See [cluster-flux-argo.md](cluster-flux-argo.md).

### 10.3 CI publishing (`.github/workflows/build-test-docker.yml`)

| Item | Behaviour |
|---|---|
| Triggers | `workflow_dispatch`, `pull_request`, push to `main`, `release: created` |
| Jobs | `version` (`git describe --tags`, fallback `v0.0.0-local`), then `ruff` (lint and `ruff format --check csdr`), then `tests` (builds with `DEV=true` and fake `DOCKER_IMAGE`/`COMMIT`, runs `pytest tests --cov=csdr` inside the image), then `build-and-push` |
| Push target | **Amazon ECR only**, through GitHub OIDC. Image `<account-id>.dkr.ecr.<region>.amazonaws.com/${vars.AWS_ECR_REPO}:${VERSION}`, plus `:latest` on `main` |
| When it pushes | Release, push to `main`, or manual dispatch. Pull requests build and test only |
| Tag format | `git describe --tags`. The only tag is `0.0.0`, so tags look like `0.0.0-<commits since tag>-g<short sha>`, e.g. `0.0.0-504-gae898ed` |
| Build args in CI | `DOCKER_IMAGE=<full ECR reference>`, `COMMIT=${{ github.sha }}` |
| GHCR | **Not pushed.** The header comment and the `REGISTRY: ghcr.io` / `IMAGE_NAME` env variables suggest GHCR, but no step logs in to or pushes to GHCR. The README says ECR only, which matches the behaviour |

To publish elsewhere, change the role, registry and repository variables in the workflow. The image itself is registry-agnostic.

## 11. Adding a dataset, geometry or indicator today

This section is a summary. The full procedure is in [adding-a-dataset.md](../30-processing/adding-a-dataset.md).

- **Dataset:** reuse `ace index` (STAC API) or `stac index` (static STAC items) when you can. Otherwise add `csdr/cli_dataset_<name>.py` with a `typer.Typer()` and `cache`/`extract`/`index` commands that end in `write_step(...)`, and register it in `csdr/cli.py` with `app.add_typer(...)`. The index output must be STAC-Geoparquet (raster) or a GeoParquet layout that `csdr/products.py` understands.
- **Geometry:** add `csdr/cli_geometry_<name>.py` with a `cache` command, then reuse `convert zip-to-parquet` and `provenance geometry`.
- **Indicator:** add the key to `KNOWN_INDICATORS` in `csdr/cli_products.py`. It must match one of the three regex families, and an indicator with the same ID must exist in the app.
- Then add Makefile targets and an Argo `WorkflowTemplate` ([workflow-templates.md](../30-processing/workflow-templates.md)).
- **Proposed** (csdr-cloud-spatial PRs #171, #172 and #173, checked 2026-11-26 at `5f06c59`, `c647c38` and `b1ce337`): a single vector file becomes a dataset or a geometry set with `convert vector-to-geoparquet`; a single-band GeoTIFF becomes a `stac-geoparquet` dataset with `convert raster-to-stac` then `stac index`; an indicator id that matches a registry family needs no code change; `vector-aggregate` and `prepare-precomputed` take their indicator ids from a specification. The proposed rows are in [adding-a-dataset.md](../30-processing/adding-a-dataset.md).

## 12. Direction of travel: generic ingestion

The code shows a move from per-dataset command groups towards generic ones. The target design is in [generic-data-ingestion.md](../30-processing/generic-data-ingestion.md).

| Evidence | Where |
|---|---|
| `stac index` is "dataset-agnostic: any dataset delivered as static STAC items referencing COGs" | `csdr/cli_dataset_stac.py` header, registered in `csdr/cli.py` as "Generic static STAC item indexer" |
| `ace index` has `# TODO: Generalise this to cli_dataset_stac.py`, and `--dataset-name` exists "because this command is being generalised" | `csdr/cli_dataset_ace.py` |
| `convert` is the "Generic conversion tools" group, but it handles shapefiles only in practice | `csdr/cli.py`, `csdr/cli_conversion.py` |
| TODOs: generalise the GeoParquet area and count paths beyond ACA and buildings, extend indicator types, read indicators from the database | `csdr/products.py`, `csdr/cli_products.py` |
| TODO to read more than Parquet in `read_geospatial_file` | `csdr/io.py` |
| `acsc2` and `cwa` cache commands are near-identical, with TODOs to factor out a shared `cache_zipped_shapefile` | `csdr/cli_geometry_acsc2.py`, `csdr/cli_geometry_cwa.py` |
| `zarr` is accepted by the app's dataset-run schema but not supported by the CLI (exploratory notebooks only) | `notebooks/` |

## 13. Known issues (checked 2026-11, `csdr-cloud-spatial@f6cda09`)

1. **Known issue: `sourceUrl` is dropped.** `_meta_provenance` replaces a missing `--source-url` with `data_url`, and `get_provenance` writes `sourceUrl` only when `source_url is None`. So `sourceUrl` is never written, and every `--source-url` value is silently discarded (`csdr/cli_provenance.py`, `csdr/provenance.py`).
2. **Known issue: malformed timestamps.** `provenanceUpdated` and the step `completed_at` values look like `...+00:00Z`: an aware ISO timestamp with an extra `Z`. Strict ISO 8601 parsers reject them.
3. **Known issue: the URL path is lower-cased** in `get_store_with_prefix_from_url` (`csdr/io.py`). Mixed-case S3 prefixes and absolute local paths with capitals (on Linux) resolve to the wrong place. `provenanceUrl` is lower-cased.
4. **Known issue: `csdr-id` is time-seeded.** `uuid5(namespace, geometry_id + now() + i)` (`csdr/geometries.py`, `csdr/cli_helpers.py`). Every convert or filter run mints new IDs, so geometry output IDs are not reproducible across runs.
5. **Known issue: the product output `id` ignores the datetime.** It hashes the product ID, geometry ID and the two provenance URLs only (`csdr/cli_products.py`), so all years of one geometry share an `id`.
6. **Known issue: the vector area path is wrong.** `_get_area_m2_from_geoparquet_sedona` (`csdr/products.py`):
   - It ignores `indicator-name` and `indicator-value` (TODO in the code).
   - It sums the **whole** area of every dataset polygon that `ST_Intersects` the geometry. There is no `ST_Intersection`, so polygons that cross the boundary are over-counted.
   - It is hard-wired to the `{dataset dir}/partition/` layout.
7. **Known issue: `consolidate` divides by `len(years)`** to compute the geometry count (`csdr/cli_products.py`). This gives a `ZeroDivisionError` if there are no time points, and a wrong count if geometries have uneven year coverage.
8. **Known issue: `.shp`-only rename.** `convert zip-to-parquet` only replaces `.shp` with `.parquet` (`csdr/cli_conversion.py`). A `.gpkg` internal path writes Parquet bytes under a `.gpkg` name.
9. **Known issue: the dataset run ID is not persisted.** It is only logged. With no `--run-id`, a geometry provenance file has `geometriesRunId: null`. Product provenance needs the run IDs copied in by hand or by the orchestrator.
10. **Known issue: POSTs are not idempotent and have no timeout or retry** (`csdr/app_integration.py`). A hung connection hangs the step, and a retry creates duplicates or a 500. The bulk geometry log line reports the full total after each batch, even if later batches fail.
11. **Known issue: region and unsigned access are hard-coded** for SedonaDB reads (`aws.region=ap-southeast-2`, `aws.skip_signature=True` in `csdr/cli_products.py` and `csdr/products.py`). Geometry Parquet files and vector partitions must be local or in a public bucket in that region. There is no S3 endpoint override anywhere.
12. **Known issue: `not-set` defaults.** `--dataset-type` and `--geometry-type` default to `not-set`, which always fails validation.
13. **Known issue: `IMAGE_REPO` and `IMAGE_TAG` are mandatory but undocumented** in the README's local setup. The `write_step` error message names the wrong variable (`COMMIT`).
14. **Known issue: README and code disagree:**
    - `pip install -e ".[dev]"` does not install the dev group.
    - The Poetry instructions are untested.
    - CI pushes to ECR only, despite the GHCR comment.
    - ACA is described as a "Zipped Shapefile", but the code reads zipped GeoPackages.
    - The quickstart cache path `./cache/eez-v4/...` differs from the Makefile's `./cache/geometries/eez-v4/...`.
    - The Docker example references a non-existent `test_script.py`.
    - `Makefile` line 3 references a non-existent `how_to_run_dataset_eez-v4_workflow.md`.
    - The `aus-states` module comments describe extract and index steps that do not exist.
15. Smaller items:
    - The `datetime` and `datetime-string-match` semantics are confusing (acknowledged in the Makefile and the code).
    - `gmw cache --out-file` is local-only.
    - `seagrass index` hard-codes its collection.
    - `toolz`, `dateutil` and `pyproj` are imported but not declared as direct dependencies.
    - `examples/global-mangrove-watch/Load_from_parquet.ipynb` imports a function that no longer exists.

**Proposed fixes in open pull requests** (checked 2026-11-26 at the heads in [section 14](#14-proposed-changes-in-open-pull-requests-checked-2026-11-26)). None of them is on `main`:

| Known issue | Pull request | Effect |
|---|---|---|
| 3, lower-cased paths | #169 | Fixed: only the URL scheme is normalised. `provenanceUrl` keeps its case (release note in the PR) |
| 6, vector area path | #173, #171 | Partly, through the new engine: `vector-aggregate` clips (`ST_Intersection`) and takes its classes and counting rule from its specification, and `vector-to-geoparquet --filter-geometry <region> --clip` clips at conversion. The `geoparquet` path of `process-geometry` is unchanged, pending a decision in #170 |
| 8, `.shp`-only rename | #171 | Fixed: `zip-to-parquet` accepts GeoPackage and GeoJSON members and writes `<member stem>.parquet` |
| 10, POSTs without timeout or retry | #169 | Partly: `(connect, read)` timeouts, configurable with `CSDR_API_CONNECT_TIMEOUT` and `CSDR_API_READ_TIMEOUT`, and redirects refused. POSTs are still not idempotent and not retried |
| 11, hard-coded region and unsigned reads | #173 | For the new `vector-aggregate` engine only, through `csdr/parquet_source.py` (region from the environment, single private objects staged with credentials). `products.py` is unchanged, pending a decision in #170 |

The inference in [adding-a-dataset.md](../30-processing/adding-a-dataset.md#23-products-and-indicators) that `sum-*-area` without `indicator-value` "probably includes zero and nodata cells" is superseded by #172: nodata cells are never counted, and the affected runs change value when they are re-run.

## 14. Proposed changes in open pull requests (checked 2026-11-26)

Four open pull requests to `csdr-cloud-spatial` would change this document. None is merged, and `main` is still `f6cda09`. They are stacked: #169 targets `main`, #171 is based on #169's branch, #172 on #171's, and #173 on #172's (it merges #172 rather than rebasing). The design conversation is issue [#170](https://github.com/SustainableDevelopmentReform/csdr-cloud-spatial/issues/170). Each row was read from the pull request's diff and body at the head shown. The pull requests' own `docs/` files are the detailed reference; this guide links to them instead of copying them.

| PR | Head | Capability | What changes for a reader of this document | Known issues addressed |
|---|---|---|---|---|
| [#169](https://github.com/SustainableDevelopmentReform/csdr-cloud-spatial/pull/169), branch `fix/fork-backports-1` | `492b187` | Case-preserving URLs, API transport hardening, `CSDR_PROVENANCE_STEPS_DIR`, `--workflow-template-*` options, `pillow>=13.0.0` | Section 3 gains `CSDR_API_CONNECT_TIMEOUT`, `CSDR_API_READ_TIMEOUT`, `CSDR_API_ORGANIZATION_ID` (sent as `x-sdf-active-organization-id` after a membership check) and `CSDR_PROVENANCE_STEPS_DIR` (overrides `/tmp/provenance-steps`). Section 5.5 gains `--workflow-template-url`, `--workflow-template-kind`, `--workflow-template-name` and `--workflow-template-digest`, written to the file and `provenanceJson` only. Section 9.1: timeouts, and redirects refused | 3; 10 partly |
| [#171](https://github.com/SustainableDevelopmentReform/csdr-cloud-spatial/pull/171), branch `feat/generic-vector-conversion-and-indicator-registry` | `5f06c59` | `convert vector-to-geoparquet`; `zip-to-parquet` on the same engine (GeoPackage and GeoJSON members); `csdr/indicators.py` registry and `helpers indicator-families`; `list-geometries-years --batch-size` and `process-geometry --geometry-ids`; `provenance ... --source-sha256 --source-version-id --provenance-extra`; `utils.partition_parquet` | Sections 5.2, 5.3, 5.4 (registry, batching, `consolidate`), 5.5, 7 and 8 | 8 |
| [#172](https://github.com/SustainableDevelopmentReform/csdr-cloud-spatial/pull/172), branch `feat/raster-to-stac-and-zonal-statistics` | `c647c38` | `convert raster-to-stac`; zonal statistics families (`mean-`, `p10/p25/p50/p75/p90-`, `valid-fraction-`, `distinct-<x>-count`); `--raster-all-touched/--raster-cell-centre`; `--percentile-method`; nodata excluded from valid cells; output `metadata` passthrough and null and NaN skipping in `parse_outputs` | Sections 5.4 (families, options), 5.6 and 8. Section 9.2: a posted product output may carry its method `metadata` (run-level keys left out, omitted when empty); the app's `POST /api/v0/product-output/bulk` already accepts an optional, nullable `metadata` per output ([OpenAPI snapshot](../../examples/downstream/openapi-reference-0.3.3.json)) | The nodata inference in adding-a-dataset.md section 2.3 |
| [#173](https://github.com/SustainableDevelopmentReform/csdr-cloud-spatial/pull/173), branch `feat/vector-aggregate-and-prepared-values` | `b1ce337` | `products vector-aggregate` (specification v1), `products prepare-precomputed` (JSON or Parquet), `products bind-regions`, `csdr/catalogue.py` reader, `csdr/parquet_source.py` staging | Sections 5.4 and 8. Section 3 gains `CSDR_PARQUET_SOURCE_MAX_BYTES` (staging limit, default 8 GiB). The toolkit makes read-only catalogue `GET`s through a new `app_integration._get` with #169's rules | 6 partly; 11 for the new engine only |

### Behaviour changes to existing commands

These are the release notes from the pull request bodies, confirmed in the code at the heads above:

1. #169: store URLs keep their case, so `provenanceUrl` of a mixed-case path is no longer lower-cased. A POST that used to hang or follow a redirect now fails with a clear error.
2. #171: `process_indicators_for_geometry` raises for an id that matches no family. The CLI already refused such ids.
3. #171: `consolidate` templates only the geometry id values in the recorded command, not every occurrence of that string.
4. #171: `zip-to-parquet` reads through pyogrio `/vsizip` from a staged copy, refuses an empty source, builds PMTiles from an EPSG:4326 copy, names the member kind in its step label and records `source_sha256`. Shapefile outputs are the same files at the same paths.
5. #171: `zip-to-parquet` output columns put `geometry` after the attribute columns instead of first (values, dtypes, CRS and paths unchanged), and zip members must be `.shp`, `.gpkg`, `.geojson` or `.json` entries. No Makefile target is affected.
6. #171: `partition_parquet`, used by `aca index`, reprojects partitions to EPSG:4326 when the source is in another CRS, uses integer bins and skips null centroids. ACA file names are unchanged.
7. #172: `sum-*-area` over an integer raster with a non-NaN nodata changes value in two cases: without `indicator-value`, nodata cells are no longer counted; with the nodata value itself selected as `indicator-value`, the result is now 0. Every `sum-*-area` target in the public Makefile selects a real class value, so none of the reference products changes. Flag runs of the two kinds for reprocessing.
8. #172: `parse_outputs` skips null and NaN indicator values instead of posting them, and posts a row's method metadata with its output, leaving out the run-level keys `command`, `geometryProvenanceUrl` and `datasetProvenanceUrl` (`RUN_LEVEL_METADATA_KEYS`). `metadata` is omitted when nothing else remains, so existing products post exactly the body they post today.

Left out of all four pull requests, for a maintainers' decision in #170: clipped area in the existing `geoparquet` path, missing coverage as an error (`--on-missing-coverage`, `--allow-empty-raster-parts`), and how `products.py` opens private sources. `sum-*-area` keeps returning 0.0 with a warning when nothing covers a geometry.

## Related

- [Web app and API](web-app.md)
- [Cluster, Flux and Argo](cluster-flux-argo.md)
- [Running a workflow end to end](../30-processing/running-a-workflow.md)
- [Adding a dataset, geometry or product](../30-processing/adding-a-dataset.md)
- [Workflow templates](../30-processing/workflow-templates.md)
- [Compute placement](../30-processing/compute-placement.md)
- [Publishing workflows with provenance](../30-processing/publishing-workflows-with-provenance.md)
- [Generic data ingestion](../30-processing/generic-data-ingestion.md)
- [API and data contract](../40-app-customisation/api-and-data-contract.md)
- [Provenance examples](../../examples/provenance/README.md)
- [Data model](../00-overview/data-model.md)
