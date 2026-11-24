# Downstream examples

**Purpose:** Small, dependency-free clients for reading an SDF deployment's public API, and a
snapshot of the reference deployment's OpenAPI document.

**Read this when:** you want working code to start a downstream application, notebook or pipeline,
or you need the API schema offline.

The rules these clients implement are explained in
[Building on the API](../../docs/50-downstream/building-on-the-api.md).

## Files

| File | What it is |
|---|---|
| `sdf_client.py` | Python 3.11+ client, standard library only (`urllib`). Library and `--demo` CLI. |
| `sdf-fetch.mjs` | Node 20+ ES module with the same features, no dependencies (global `fetch`). Library and `--demo` CLI. |
| `openapi-reference-0.3.3.json` | Snapshot of `GET https://data.dev.sd17.org/api/v0/doc`, API version 0.3.3, OpenAPI 3.0. Identical to the live document on 2026-11-24. |

## What both clients do

| Feature | Python | Node |
|---|---|---|
| Configuration from `SDF_BASE_URL` (default `https://data.dev.sd17.org`), optional `SDF_API_KEY` → `x-api-key`, optional `SDF_ACTIVE_ORGANIZATION_ID` → `x-sdf-active-organization-id` | `SDFClient.from_env()` | `createSdfClient()` |
| Unwrap the `{statusCode, message, data}` envelope; raise with `status`, `message`, `description`, 422 `issues` | `SDFClient.get`, `SDFError` | `get`, `SdfError` |
| Retry 408, 429, 5xx and network errors: up to 4 attempts, 30 s budget, exponential backoff with full jitter, `Retry-After` honoured | `_request` | `request` |
| Paginate with `page`/`size`, `sort=name&order=asc` by default, de-duplicate by `id`, check `totalCount` | `iter_pages` | `iterPages` |
| List products (with filters such as `datasetId`, `geometriesId`, `indicatorId`) | `iter_products` | `iterProducts` |
| Resolve a product's main run to a citable summary (run ids, time points, indicators and units, `dataUrl`, `provenanceUrl`, `imageTag`, `imageCode`, `workflowDag`, console path) and check `provenanceJson.geometriesRunId` | `resolve_main_run` | `resolveMainRun` |
| Values from `/product-run/{id}/outputs/export` filtered by `indicatorId`, `geometryOutputId`, `timePoint` (each a string or list) | `export_product_outputs` | `exportProductOutputs` |
| Boundary attributes page by page | `iter_geometry_outputs` | `iterGeometryOutputs` |
| Boundary GeoJSON (`/outputs/export?geometryOutputIds=`) | `export_geometries` | `exportGeometries` |
| One vector tile (bytes) | `geometry_tile` | `geometryTile` |
| Indicator registry | `list_indicators` | `listIndicators` |
| Run fingerprint of a product set | `run_fingerprint` | `runFingerprint` |
| `s3://bucket/key` → `https://bucket.s3.amazonaws.com/key` for public-read buckets | `s3_to_https` | `s3ToHttps` |

They do not cache, rate-limit or coalesce. Put those in your application (see
[Building on the API §5](../../docs/50-downstream/building-on-the-api.md#5-caching-rate-limits-and-retries)).

## Run the demos

Both demos run anonymously against the reference deployment, list the products the caller can see,
print the run fingerprint of that set, summarise one product's main run, and print one boundary's
values. Run them from the repository root.

```bash
python3 -I examples/downstream/sdf_client.py --demo
python3 -I examples/downstream/sdf_client.py --demo --product c3ebeeb6-83ec-4b13-8985-88178d643984
node examples/downstream/sdf-fetch.mjs --demo
SDF_BASE_URL=https://<app-host> node examples/downstream/sdf-fetch.mjs --demo
```

Both were run successfully on 2026-11-24 (Python 3.11.6 and 3.13, Node 24). Abridged output:

```text
Base URL: https://data.dev.sd17.org  (API key: not set, anonymous)

Products readable by this caller: 7
  f6a226f5-b518-4ece-b606-f0e29273b1d2  global   mainRun=7f13e889-9c74-5e98-b1cd-a499d9972d58  Global Seagrass 10m Sentinel-2 by Exclusive Economic Zone
  ...

Main run of Global Seagrass 10m Sentinel-2 by Exclusive Economic Zone:
  productId        f6a226f5-b518-4ece-b606-f0e29273b1d2
  productRunId     7f13e889-9c74-5e98-b1cd-a499d9972d58
  geometriesRunId  3e55c4fd-c4cd-5a66-b32b-7bfafc31bc75
  outputCount      654
  timePoints       ['2020-01-01T00:00:00.000Z', '2024-01-01T00:00:00.000Z']
  indicators       sum-seagrass-area (m²)
  workflowDag      2 step(s)
  console          https://data.dev.sd17.org/console/product/run/7f13e889-9c74-5e98-b1cd-a499d9972d58
```

Exit codes: `0` success, `1` no products visible, `2` API error (with a hint for 403 and 404).

If Python reports `CERTIFICATE_VERIFY_FAILED` on macOS, the python.org build has no CA bundle
configured. Run its `Install Certificates.command`, or set `SSL_CERT_FILE=/etc/ssl/cert.pem` for the
command.

## Use as a library

Python (put `examples/downstream` on `sys.path` or copy the file):

```python
from sdf_client import SDFClient, run_fingerprint

sdf = SDFClient.from_env()
products = list(sdf.iter_products(indicatorId="sum-mangrove-area"))
print(run_fingerprint(products))
run = sdf.resolve_main_run(products[0]["id"])
areas = {a["id"]: a["name"] for a in sdf.iter_geometry_outputs(run["geometriesRunId"])}
rows = sdf.export_product_outputs(run["productRunId"],
                                  indicator_ids=run["indicators"][0]["id"],
                                  geometry_output_ids=list(areas)[:5])
for row in rows:
    print(run["productRunId"], row["geometryOutputName"], row["timePoint"], row["value"])
```

Node:

```js
import { createSdfClient } from './sdf-fetch.mjs'

const sdf = createSdfClient()
const run = await sdf.resolveMainRun('f6a226f5-b518-4ece-b606-f0e29273b1d2')
const rows = await sdf.exportProductOutputs(run.productRunId, {
  indicatorId: run.indicators[0].id,
  timePoint: run.timePoints.at(-1),
})
console.log(run.productRunId, rows.length)
```

Keep `SDF_API_KEY` in server-side configuration only. Never bundle either client with a key into
browser code.

## The OpenAPI snapshot

`openapi-reference-0.3.3.json` is the OpenAPI 3.0 document served by the reference deployment at
API version 0.3.3 (`csdr-cloud-spatial-app@580f2c2`). It lists 82 paths, including write and admin
endpoints a downstream reader does not need. Its `servers` entry is `https://data.dev.sd17.org`.

- Always prefer the live document of the deployment you call: `GET https://<app-host>/api/v0/doc`
  (browse it at `/api/v0/scalar`). Check `GET /api/v0/version` to see which version you are talking to.
- Use the snapshot for offline reading, code generation experiments, or diffing against a newer
  version:

  ```bash
  curl -sS https://data.dev.sd17.org/api/v0/doc -o /tmp/openapi-live.json
  python3 -I -c "import json,sys; a=json.load(open(sys.argv[1])); b=json.load(open(sys.argv[2])); print(a['info']['version'], b['info']['version'], sorted(set(a['paths'])^set(b['paths'])))" \
    examples/downstream/openapi-reference-0.3.3.json /tmp/openapi-live.json
  ```

- Paths in the document use `:id` placeholders (for example `/api/v0/product/:id`).
- The document declares `ApiKeyAuth` (`x-api-key`) but does not mark which `GET` routes accept
  anonymous reads. In 0.3.3 the dataset, geometries, product, run, output and indicator reads used
  here allow anonymous access to `public`/`global` resources when the deployment enables it.

To update the snapshot after an upstream release, save the new document as
`openapi-reference-<version>.json`, update this README and the links in
`docs/50-downstream/building-on-the-api.md`, and remove the old file.

## Related

- [Building on the API](../../docs/50-downstream/building-on-the-api.md)
- [Worked example: Global Ocean Accounts Dashboard](../../docs/50-downstream/example-ocean-accounts-dashboard.md)
- [API and data contract](../../docs/40-app-customisation/api-and-data-contract.md)
- `csdr-cloud-spatial/notebooks/sdf-public-api-demo.ipynb`: the same anonymous pattern as a notebook
