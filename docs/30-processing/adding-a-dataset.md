# Adding a dataset, geometry or product

**Purpose:** How to add a new dataset, geometry set, and product or indicator with the toolkit as it is today. It covers which ingestion path to use, what code to change, what to create in the app, what to add to the cluster repository, and how to test.

**Read this when:** a new data source or boundary set has to appear in the app, or a new indicator has to be computed for an existing dataset.

Checked against `csdr-cloud-spatial@f6cda09` (2026-11). The generic replacement for the per-dataset pattern described here is proposed in [generic-data-ingestion.md](generic-data-ingestion.md). Command options are in [processing-toolkit.md](../10-components/processing-toolkit.md#5-cli-reference).

Rows and notes marked **Proposed (PR #N)** describe open pull requests to `csdr-cloud-spatial`, checked on 2026-11-26 at their heads: #171 at `5f06c59`, #172 at `c647c38`, #173 at `b1ce337`. They are not on `main`. Summary: [processing-toolkit.md section 14](../10-components/processing-toolkit.md#14-proposed-changes-in-open-pull-requests-checked-2026-11-26).

## 1. What you are adding

| Thing | Where it lives | Created by |
|---|---|---|
| Dataset, geometries, product, indicator (parent records) | App database | You, in the app UI or API, **before** any processing |
| Ingestion commands (if the source shape is new) | `csdr-cloud-spatial/csdr/cli_dataset_<name>.py` or `cli_geometry_<name>.py` | Pull request to the public toolkit |
| Indicator key | `KNOWN_INDICATORS` in `csdr-cloud-spatial/csdr/cli_products.py` | Pull request to the public toolkit |
| Local recipe | `csdr-cloud-spatial/Makefile` targets | Pull request to the public toolkit |
| Cloud recipe | An Argo `WorkflowTemplate` in the private cluster repository | Change in the cluster repository ([workflow-templates.md](workflow-templates.md)) |
| Files | `{root}/datasets/...`, `{root}/geometries/...`, `{root}/products/...` | The toolkit at run time |
| Runs and outputs | App database | `csdr provenance ... --post-to-database` |

## 2. Choose the ingestion path

### 2.1 Datasets

The product engine (`csdr/products.py`) can only read two `dataType` values. Every dataset must end up as one of them:

- `stac-geoparquet`: a STAC-Geoparquet index of COGs, used for raster area indicators.
- `geoparquet`: in one of the two vector layouts that `products.py` hard-codes.

| Source shape | Path | New code? | Resulting `dataType` | Pattern file |
|---|---|---|---|---|
| Collection in a **STAC API** (COG assets) | `csdr ace index --source-stac-url <api> --stac-collection <id> --target-filename <slug> --dataset-name "<Name>"` | No | `stac-geoparquet` | `csdr/cli_dataset_ace.py`; Makefile `dataset-dep-mangrove-index-local` |
| **Static STAC items** (JSON files referencing COGs; no API) | `csdr stac index --source-stac-items <a.json>,<b.json> --target-filename <slug> --asset-name <band> --dataset-name "<Name>"` | No | `stac-geoparquet` | `csdr/cli_dataset_stac.py` |
| **Zipped GeoTIFFs** (no STAC) | GMW-style `cache`, then `extract` (COG and STAC item per TIFF), then `index` | Yes: copy and adapt. The collection name `gmw`, the asset key `mangrove` and the datetime rules are hard-coded in `cli_dataset_gmw.py` | `stac-geoparquet` | `csdr/cli_dataset_gmw.py` |
| **Zipped vector polygons** (GeoPackage or shapefile) to measure *area of* | ACA-style `extract`, then `index` (merged GeoParquet, PMTiles, and `partition/*.parquet` on an 18° grid) | Yes: copy and adapt. The layer path `Reef-Extent/reefextent.gpkg` is hard-coded | `geoparquet` | `csdr/cli_dataset_aca.py` |
| **Remote partitioned Parquet** of features to *count* (e.g. building footprints) | Buildings-style bounding-box index of the remote files (`buildings.parquet`) | Yes, plus a `products.py` change unless the layout is identical | `geoparquet` (`count-*` indicators only) | `csdr/cli_dataset_buildings.py`, `_get_count_points_in_polygon_geoparquet` in `csdr/products.py` |
| **Any single vector file** (shapefile, GeoPackage, GeoJSON or GeoParquet, zipped or not) to measure *area of* | Proposed (PR #171): `csdr convert vector-to-geoparquet --source <file> --target-location <dir> --target-filename <slug> --partition` | No | `geoparquet` | [vector-conversion.md](https://github.com/SustainableDevelopmentReform/csdr-cloud-spatial/blob/feat/generic-vector-conversion-and-indicator-registry/docs/vector-conversion.md) on the PR branch |
| **Single-band GeoTIFF**, categorical or continuous, without STAC | Proposed (PR #172): `csdr convert raster-to-stac --asset-name <band> --datetime <date> [--tile-degrees <d>]`, then `csdr stac index` over `items/*.json` | No | `stac-geoparquet` | [raster-to-stac.md](https://github.com/SustainableDevelopmentReform/csdr-cloud-spatial/blob/feat/raster-to-stac-and-zonal-statistics/docs/raster-to-stac.md) on the PR branch |
| NetCDF, Zarr, CSV, non-COG GeoTIFF without zip, WMS, anything else | Not supported. Convert to COGs with STAC items outside the toolkit, then use `stac index` | n/a | n/a | [generic-data-ingestion.md](generic-data-ingestion.md) |

Prefer the two no-code paths. If a source can be published as static STAC items over COGs, do that and use `stac index`.

For vector area datasets, read the known issues first. The GeoParquet area path ignores `indicator-name` and `indicator-value`, and it over-counts polygons that cross the geometry boundary because it does not clip them ([processing-toolkit.md](../10-components/processing-toolkit.md#13-known-issues-checked-2026-11-csdr-cloud-spatialf6cda09)). Proposed (PR #171, PR #173): clip at conversion with `vector-to-geoparquet --filter-geometry <region> --clip`, or measure with `products vector-aggregate`, which clips and declares its counting rule (section 2.3).

### 2.2 Geometries

| Source shape | Path | New code? |
|---|---|---|
| Zipped **shapefile** at a stable URL | A new `cache` command (`cli_geometry_<name>.py`), then `csdr convert zip-to-parquet --name-field <unique column>`, then `csdr provenance geometry` | Yes, a small one: copy `csdr/cli_geometry_aus_states.py` (it requires `--target-location`, which is the cleaner pattern) |
| Zipped shapefile you stage yourself | Upload the zip to `{root}/geometries/<slug>/<ver>/raw/`, then `convert zip-to-parquet`, then `provenance geometry` | No, but the provenance DAG will have no cache step |
| Subset of an existing geometry set | `csdr helpers filter-geometries-by-name --source-url <parquet> --target-url <runs/{run_id}/x.parquet> --geometry-names a,b`, then `provenance geometry` | No. The `csdr-id`s are regenerated |
| Zipped GeoPackage | Not supported by `convert zip-to-parquet` (only `.shp` is renamed to `.parquet`) | Convert to a zipped shapefile first, or fix the rename in `cli_conversion.py` |
| GeoJSON, GeoParquet, a WFS service | Not supported directly | Produce a GeoParquet with `csdr-id` and `csdr-name` columns some other way, then run `provenance geometry`. The columns are documented in [processing-toolkit.md](../10-components/processing-toolkit.md#52-geometries) |
| Zipped GeoPackage (single layer) or GeoJSON | Proposed (PR #171): `convert zip-to-parquet` as for a shapefile. The output is `<member stem>.parquet` | No |
| GeoPackage, GeoJSON or GeoParquet file, zipped or not | Proposed (PR #171): `csdr convert vector-to-geoparquet --source <file> --name-field <unique column> [--where "<filter>"] [--create-pmtiles]` into `runs/{run_id}/`, then `provenance geometry` | No |

Requirements for every geometry set:

- Polygon or MultiPolygon geometries only.
- `--name-field` values must be **unique and non-blank**. The app enforces unique names per geometries run (`geometry_name_per_run`).
- Geometries are reprojected to EPSG:4326 for the app, while the Parquet file keeps the native CRS.
- The geometry Parquet must be on local disk or in a public-read bucket in `ap-southeast-2`, because SedonaDB reads it unsigned with that region hard-coded.

The existing `eez cache` and `aus-states cache` commands accept any `--source-url` and write `{target}/{basename}`. You *can* reuse them for another zip, but the provenance step label ("Cache EEZ zip file from source") would then be wrong. Add a dedicated command instead.

### 2.3 Products and indicators

A product is one dataset × one geometry set. It needs no new code if:

- the indicator key already exists in `KNOWN_INDICATORS`; or
- the new key matches an existing family: `sum-<x>-area`, `count-<x>`, or `percent-<x>-area` (which needs `sum-<x>-area` in the same run).

Proposed (PR #171): with the indicator registry, a key that matches a family needs no change at all. Today it must still be added to `KNOWN_INDICATORS` (first row below).

| Need | Change |
|---|---|
| New area indicator for a raster, e.g. `sum-kelp-area` | Add the key to `KNOWN_INDICATORS` (`csdr/cli_products.py`). No `products.py` change |
| Percentage of geometry area | Add `percent-<x>-area` and request it together with `sum-<x>-area` |
| A new statistic (mean, max, class histogram, ...) | New regex family and computation in `process_indicators_for_geometry` (`csdr/products.py`), plus the key in `KNOWN_INDICATORS` |
| Proposed (PR #171): a new key that follows a family | No change: the registry accepts it. Check with `csdr helpers indicator-families` |
| Proposed (PR #172): mean, percentiles, valid fraction or distinct class count of a raster | No code: `mean-<x>`, `p10-<x>` to `p90-<x>`, `valid-fraction-<x>`, `distinct-<x>-count` over a `stac-geoparquet` dataset. A boundary with no valid cell raises instead of giving 0. See [zonal-statistics.md](https://github.com/SustainableDevelopmentReform/csdr-cloud-spatial/blob/feat/raster-to-stac-and-zonal-statistics/docs/zonal-statistics.md) on the PR branch |
| Proposed (PR #173): areas, counts, attribute sums or distinct attribute values over a vector dataset, with a declared counting rule | No code: `csdr products vector-aggregate --spec <specification v1>`. Indicator ids come from the specification, not the registry. See [vector-aggregate.md](https://github.com/SustainableDevelopmentReform/csdr-cloud-spatial/blob/feat/vector-aggregate-and-prepared-values/docs/vector-aggregate.md) on the PR branch |
| Proposed (PR #173): values already computed elsewhere | No code: `csdr products bind-regions`, then `csdr products prepare-precomputed`, with the dataset run declared through `csdr provenance dataset --provenance-extra`. See [precomputed-products.md](https://github.com/SustainableDevelopmentReform/csdr-cloud-spatial/blob/feat/vector-aggregate-and-prepared-values/docs/precomputed-products.md) on the PR branch |
| A new vector layout | New branch in `_get_area_m2_from_dataset_geometry` (or a sibling function) in `csdr/products.py`, keyed on something more specific than `dataType == "geoparquet"` (today that branch always assumes `{dir}/partition/`) |

`indicator-name` in `--indicators-to-extract` is the **band or asset key** of the dataset:

- `mangrove` for GMW (set in `cli_dataset_gmw.py`);
- `seagrass` for DEP Seagrass;
- whatever you pass to `stac index --asset-name`.

It is also the name of the output folder, and it must be passed again to `consolidate --indicator-name`. `indicator-value` selects the pixel values to count. It can be a number or a comma-separated string. With `null`, every cell inside the geometry that is not NaN is counted. For integer rasters loaded without a NaN nodata value, that probably includes zero and nodata cells (inferred from `xarray_calculate_area_m2` in `csdr/utils.py`), so always set a value.

Proposed (in csdr-cloud-spatial PR #172, checked 2026-11-26 at `c647c38`): validity (finite and not the declared nodata) is decided before the class selection, so nodata cells are never counted. This supersedes the inference above. `sum-*-area` runs over integer rasters with a non-NaN nodata change value when they are re-run in two cases: without `indicator-value`, and with the nodata value itself selected as `indicator-value` (now 0). Every `sum-*-area` target in the public Makefile selects a real class value, so the reference products do not change (release note in the PR).

## 3. Code changes in the toolkit

Make these changes in a branch of the public `csdr-cloud-spatial` repository.

| File | Change |
|---|---|
| `csdr/cli_dataset_<name>.py` or `csdr/cli_geometry_<name>.py` | New Typer sub-app. Each command must end with `write_step(label=..., inputs=..., outputs=...)` so that it appears in `workflowDag`. Fan-out commands (one invocation per item) should **not** write a step. Write a summary step in the command that follows, with `source_function=` pointing at the fan-out function, as `gmw index` does for `gmw extract` |
| `csdr/cli.py` | Import the app and register it: `app.add_typer(<name>_app, name="<name>", help="...")` |
| `csdr/cli_products.py` | Add new indicator keys to `KNOWN_INDICATORS` |
| `csdr/indicators.py` (proposed, PR #171) | The indicator registry. A key that follows a family needs no change. A new statistic is a new family: a regex, a handler in `process_indicators_for_geometry` and tests |
| `csdr/products.py` | Only for new statistics or new vector layouts (section 2.3) |
| `Makefile` | Add `<kind>-<slug>-<step>-local`, `-s3` and `provenance-...-db` targets, following the existing ones. The Makefile is the reference that the cluster templates are built from |
| `tests/` | Add a unit test with a tiny local fixture (see `tests/conftest.py`, which provides a moto S3 server) |
| `README.md` | Add the dataset to the dataset table |

Minimal shape of a new dataset module. This is an illustration that follows `cli_dataset_stac.py` and `cli_dataset_ace.py`:

```python
# csdr/cli_dataset_example.py
import logging

import typer

from csdr.io import get_store_with_prefix_from_url
from csdr.provenance import write_step

example_app = typer.Typer()
logger = logging.getLogger(__name__)


@example_app.command("index")
def index_example(
    source_location: str = typer.Option(..., help="Where the source files are."),
    target_location: str = typer.Option(..., help="Local or s3:// folder for the index."),
    target_filename: str = typer.Option(..., help="Index file name without extension."),
    overwrite: bool = typer.Option(True, help="Replace existing index file"),
) -> None:
    target_store = get_store_with_prefix_from_url(target_location)
    # ... read sources, write f"{target_filename}.parquet" to target_store ...
    write_step(
        label="Index Example source into a single parquet file",
        inputs={"source_location": source_location},
        outputs={"target_file": f"{target_location}/{target_filename}.parquet"},
    )
```

```python
# csdr/cli.py
from csdr.cli_dataset_example import example_app
app.add_typer(example_app, name="example", help="Cache and process the Example dataset.")
```

Rules the code must respect:

- Read and write only through `csdr/io.py` (`get_store_with_prefix_from_url`, `write_json`, `write_gdf_to_parquet`, `read_geospatial_file`) so that local and `s3://` both work.
- Never hard-code a bucket. Take every location as an option.
- Make local STAC hrefs absolute, as `gmw extract` does. Relative hrefs break when the index is read from another directory.
- Do not mint IDs from the current time if you want reproducible runs. The existing `csdr-id` behaviour is a known issue, not a pattern to copy.

After the pull request is merged to `main`, CI builds and pushes a new image tag `0.0.0-<n>-g<sha>` to ECR ([processing-toolkit.md](../10-components/processing-toolkit.md#103-ci-publishing-githubworkflowsbuild-test-dockeryml)). The cluster templates must reference that tag (or `latest`).

## 4. Naming conventions

| Item | Convention | Examples (reference deployment) |
|---|---|---|
| Dataset slug | lower-case kebab, source plus variant | `gmw-v4`, `seagrass`, `seagrass-global`, `aca`, `buildings` |
| Geometry slug | lower-case kebab | `eez-v4`, `acsc2`, `cwa`, `aus-states` |
| Product slug | `<dataset-slug>-<geometry-slug>` | `gmw-v4-eez`, `seagrass-global-eez` |
| Version segment | dashed semver | `0-0-1`. Bump it when the source release or the output layout changes. Re-processing the same inputs uses a new run ID, not a new version |
| Index file name | `<slug>.parquet` (`--target-filename`) | `seagrass-global.parquet` |
| Run IDs | Lower-case. UUIDs from `csdr helpers create-run-id` in Argo | `7f13e889-9c74-5e98-b1cd-a499d9972d58` |
| Indicator ID (app) = indicator key (CLI) | `sum-<thing>-area`, `count-<thing>`, `percent-<thing>-area` | `sum-seagrass-area` |
| `indicator-name` (band or asset key) | Short, stable, snake or plain case | `mangrove`, `global_seagrass` |
| Argo template names | `dataset-<slug>`, `geometry-<slug>`, `product-<dataset-slug>-<geometry-slug>` | Described in [workflow-templates.md](workflow-templates.md) |

Use lower case throughout. The toolkit lower-cases the directory part of every URL (known issue), so mixed-case slugs produce files at a different path from the one you passed.

## 5. What to create in the app first

Use the UI or the API; the exact `curl` calls are in [running-a-workflow.md](running-a-workflow.md#2-create-the-parent-records-in-the-app).

1. **Geometries** (`POST /api/v0/geometries`): `name`, `description`, `sourceUrl`, `sourceMetadataUrl`. Note its `id` for `provenance geometry --id`.
2. **Dataset** (`POST /api/v0/dataset`): the same fields. Note its `id` for `provenance dataset --id`.
3. **Indicator** (`POST /api/v0/indicator/measured`): `id` **equal to the CLI key**, plus `name` and `unit` (required). `description` and `categoryId` are optional. Skip this if `GET /api/v0/indicator/<key>` already returns 200.
4. **Product** (`POST /api/v0/product`): `name`, `datasetId`, `geometriesId`. Note its `id` for `--product-id`. It also becomes the consolidated Parquet file name.

Create them with the same API key and organisation context that the toolkit will use. The toolkit sends no `x-sdf-active-organization-id` header, and writes to a record in another organisation fail with 403.

If the data is in S3 and you want PMTiles, the app's `PMTILES_ALLOWED_ORIGINS` must contain the bucket's `https://<data-bucket>.s3.amazonaws.com` origin. See [connecting-the-app-to-data.md](../20-deployment/connecting-the-app-to-data.md).

## 6. What to add in the cluster repository

Add one `WorkflowTemplate` per new recipe in the private cluster repository, following [workflow-templates.md](workflow-templates.md):

- `dataset-<slug>`: one step per CLI command, then a `provenance dataset` step that receives every step file through `--workflow-dag`.
- `geometry-<slug>`: `create-run-id`, then `cache`, then `convert`, then `provenance geometry --run-id ... --post-geometry-outputs`.
- `product-<dataset>-<geometry>`: a thin wrapper around the shared product engine, with parameters for the product ID, dataset and geometry provenance URLs, the dataset run ID, the geometries run ID, years, `indicators-to-extract`, `indicator-name`, `load-kwargs` and memory.

Only the provenance step mounts the API secret. Resources for `process-geometry` are sized as described in [compute-placement.md](compute-placement.md).

## 7. Test locally first

1. Run the whole sequence on a laptop with `ROOT=./cache`, as in [running-a-workflow.md](running-a-workflow.md). Use a local app, or a scratch organisation on a remote app.
2. Process **one or two small geometries** for **one year** at a coarse resolution, e.g. `--load-kwargs '{"resolution": 500, "crs": "epsg:6933"}'`.
3. Sanity-check the values:
   - Area indicators are in m².
   - A `percent-*` value must be between 0 and 100.
   - A geometry with no data must give `0.0`.
   - Coarse and finer resolutions should agree to within a few per cent for large areas.
4. Inspect each provenance file: a non-empty `workflowDag`, the correct `dataType`, and `source.github` links that resolve.
5. Re-run with S3 as `ROOT` and a finer resolution for the same geometries, reading through the same code paths the cluster will use.
6. Only then run the Argo template, first with a filtered geometry set or a single year, then in full.
7. Delete the test runs from the app (`DELETE /api/v0/{dataset,geometries,product}-run/{id}`), or keep them as drafts and set the production run as main.

## 8. Checklist

- [ ] The source shape is mapped to a path in section 2. The no-code path is used where possible.
- [ ] Any new module calls `write_step` at the end of every non-fan-out command, and is registered in `csdr/cli.py`.
- [ ] New indicator keys are in `KNOWN_INDICATORS` and match a supported family.
- [ ] Proposed (PR #171), once your image has the registry: the key matches a family listed by `csdr helpers indicator-families`, and no `KNOWN_INDICATORS` edit is needed.
- [ ] `products.py` is changed only if the statistic or vector layout is new, and that change has a test.
- [ ] Makefile `-local`, `-s3` and `provenance-...-db` targets are added.
- [ ] Slugs and versions are lower-case kebab with a dashed semver version.
- [ ] The geometry `--name-field` is unique and non-blank. The geometries are Polygon or MultiPolygon.
- [ ] The geometries, dataset, measured indicator (ID = key) and product exist in the app, in the organisation the API key resolves to.
- [ ] `PMTILES_ALLOWED_ORIGINS` includes the data bucket origin, if PMTiles are registered.
- [ ] The local run passes at coarse resolution and the values pass the sanity checks.
- [ ] The toolkit pull request is merged, and the new image tag is published to the registry.
- [ ] The `WorkflowTemplate` is added in the cluster repository and references the new image tag.
- [ ] After the cluster run: the three main runs are set, the product summary is refreshed, and visibility is set ([running-a-workflow.md](running-a-workflow.md#6-api-calls-the-toolkit-does-not-make)).

## Related

- [Processing toolkit reference](../10-components/processing-toolkit.md)
- [Running a workflow end to end](running-a-workflow.md)
- [Workflow templates](workflow-templates.md)
- [Generic data ingestion](generic-data-ingestion.md)
- [Compute placement](compute-placement.md)
- [Connecting the app to data](../20-deployment/connecting-the-app-to-data.md)
- [Data model](../00-overview/data-model.md)
