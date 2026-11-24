# Building downstream applications on the SDF API

**Purpose:** Tell you how to build an application, site, notebook or pipeline that reads data from a
deployment of the Spatial Data Framework (SDF) through its public REST API, without breaking when
the deployment re-runs products, and without overloading it.

**Read this when:** you are writing code that calls `/api/v0` on someone else's SDF deployment (or
your own) and shows, saves or republishes the results.

Facts below were checked on 2026-11-24 against the reference deployment
`https://data.dev.sd17.org` (API version 0.3.3, `csdr-cloud-spatial-app@580f2c2`) unless marked
otherwise. A worked example of everything here is the
[Global Ocean Accounts Dashboard](example-ocean-accounts-dashboard.md). Runnable clients are in
[`examples/downstream/`](../../examples/downstream/README.md).

## 1. API at a glance

| Item | Value |
|---|---|
| Base URL | `https://<app-host>/api/v0` (reference: `https://data.dev.sd17.org/api/v0`) |
| OpenAPI 3.0 document | `GET /api/v0/doc` (snapshot: [`openapi-reference-0.3.3.json`](../../examples/downstream/openapi-reference-0.3.3.json)) |
| Interactive docs | `GET /api/v0/scalar` |
| Build and version | `GET /api/v0/version` → `data.{name, version, commit, buildTime, environment}` |
| Liveness | `GET /api/v0/healthcheck`, `GET /api/v0/readiness` |
| Methods a reader needs | `GET` only |
| Success envelope | `{"statusCode": 200, "message": "OK", "data": …}` |
| Error envelope | `{"statusCode": <n>, "message": "…", "data": null, "description": "…"}` |
| Validation error | HTTP 422, `data.issues[] = {path, message, code}` |
| List pagination | `page` (1-based) and `size`; default `size` 10; response `data.{totalCount, pageCount, data[]}` |
| Export endpoints | unpaginated, response `data.data[]` |
| Auth header | `x-api-key: <api-key>` (optional for public data) |
| Organisation header | `x-sdf-active-organization-id: <organisation id>` (only for keys of multi-organisation users) |
| Rate limits | 50 requests/s per client IP (all requests); 10,000 requests/hour per API key |

The route handlers are in `csdr-cloud-spatial-app/apps/server/src/routes/`. The resource model and
its fields are described in [API and data contract](../40-app-customisation/api-and-data-contract.md);
this document only covers what a downstream reader needs.

### Resources a reader uses

| Resource | Path | What it is to you |
|---|---|---|
| `product` | `/product`, `/product/{id}` | A dataset summarised over a set of boundaries. Stable identity. `mainRunId` points at the current version. |
| `product-run` | `/product-run/{id}` | One immutable computation of a product. Carries provenance and an `outputSummary`. |
| product outputs | `/product-run/{id}/outputs`, `/outputs/export` | Values: one row per indicator × time point × boundary. |
| `geometries` | `/geometries`, `/geometries/{id}` | A boundary set (for example exclusive economic zones). |
| `geometries-run` | `/geometries-run/{id}` | One immutable import of a boundary set. |
| geometry outputs | `/geometries-run/{id}/outputs`, `/outputs/export`, `/outputs/mvt/{z}/{x}/{y}`, `/geometry-output/{id}` | Individual boundaries: attributes, GeoJSON, vector tiles. |
| `dataset`, `dataset-run` | `/dataset`, `/dataset-run/{id}` | The source raster or vector data a product was computed from. |
| `indicator` | `/indicator`, `/indicator/measured/{id}`, `/indicator/derived/{id}` | What a value means and its unit (for example `sum-seagrass-area`, `m²`). |

Paths in the OpenAPI document use `:id`; substitute the identifier.

### Errors you must handle

| Status | Meaning for a reader | Retry? |
|---|---|---|
| 401 | The endpoint requires a signed-in caller (not the case for the public reads below) | No |
| 403 `Invalid API key.` | The `x-api-key` value is wrong or revoked. This body comes from the auth layer and has a different shape: `{"message", "code": "INVALID_API_KEY", "statusCode"}` | No; fix the key |
| 403 `Anonymous public access is disabled` | The deployment requires a key for every read | No; configure a key |
| 404 | The resource does not exist **or** this caller may not read it (private resources return 404, not 403) | No |
| 408 | Request timeout | Yes |
| 422 | Bad query, e.g. `page=0` or `timePoint=2024` (must be an ISO date-time) | No; fix the request |
| 429 `Too many requests` | Rate limit | Yes, with backoff |
| 5xx | Server or upstream failure | Yes, with backoff |

Example 422 (verified):

```json
{"statusCode":422,"message":"Validation Error","data":{"issues":[{"path":"page","message":"Too small: expected number to be >0","code":"too_small"}]}}
```

### Pagination

1. Pass `page` and `size` explicitly. Default `size` is 10 (`csdr-cloud-spatial-app/apps/server/src/utils/query.ts`).
   There is no upper bound on `size` for the resource lists used here (only `/data-library` caps it at 100);
   prefer `size=100` and loop.
2. Loop until `page >= pageCount`, or assert `totalCount <= size` if you fetch one page.
3. Always pass `sort=name&order=asc` (or another unique column) when you page.

Known issue: the default order is `createdAt desc` only, with no unique tie-breaker, so unsorted
pages overlap and skip rows. (Inferred cause: all geometry outputs and product outputs of one run are
inserted in bulk and share timestamps.) Paging the 328 outputs
of the reference EEZ geometries run with `size=50` and no `sort` returned 328 rows but only 287
unique ids; with `sort=name&order=asc` it returned all 328 (checked 2026-11-24). De-duplicate by
`id` and compare the unique count with `totalCount`. The example clients do both.

## 2. Authentication and access

| Caller | How | Sees |
|---|---|---|
| Anonymous | No headers | `global` resources in lists; `global` and `public` resources by id. Only when the deployment sets `ACCESS_CONTROL_ALLOW_ANONYMOUS_PUBLIC=true` |
| API key | `x-api-key: <api-key>` | What the key's owner sees in the active organisation, plus everything `global` |
| API key, multi-organisation user | add `x-sdf-active-organization-id` | As above, for the named organisation |

Rules (from `csdr-cloud-spatial-app/apps/server/src/lib/auth/authorization.ts` and
`docs/requirements/access-control.md` in the same repo):

1. Visibility is `private`, `public` or `global`. `public` and `global` are both readable without
   signing in. Only `global` is listed across organisations and to anonymous callers; a `public`
   resource is reachable only if you already know its id.
2. Runs and outputs have no visibility of their own. `product-run` and product outputs inherit from
   the `product`; `geometries-run` and `geometry-output` from the `geometries`; `dataset-run` from the
   `dataset`.
3. `ACCESS_CONTROL_ALLOW_ANONYMOUS_PUBLIC` defaults to `false` when `NODE_ENV=production`. The
   reference deployment enables it. If it is off, every anonymous call returns 403.
4. API keys are created by a signed-in user at `/console/me/api-keys` and authenticate as that user.
   Treat a key as a server-side secret: never put it in browser code, a public repository, a
   notebook output or a URL.
5. Prefer anonymous access for public data. Use a key only to read non-public resources, and then
   only from a server you control.

## 3. Recommended call sequence: discovery → identity → values

```mermaid
sequenceDiagram
    participant C as Your code
    participant A as SDF API /api/v0
    C->>A: GET /product?page=1&size=50 (discovery)
    A-->>C: products with id, visibility, mainRunId
    C->>A: GET /product/{productId} (identity and version)
    A-->>C: mainRunId, mainRun.{geometriesRun, outputSummary, provenance}
    C->>A: GET /geometries-run/{geometriesRunId}/outputs?page&size&sort=name (boundary attributes)
    A-->>C: id, name, properties per boundary
    C->>A: GET /product-run/{mainRunId}/outputs/export?indicatorId&geometryOutputId (values)
    A-->>C: indicator x timePoint x boundary rows
    C->>A: GET /geometries-run/{id}/outputs/export?geometryOutputIds or /mvt/{z}/{x}/{y} (shapes, optional)
```

Set up once:

```bash
B=https://data.dev.sd17.org/api/v0
P=f6a226f5-b518-4ece-b606-f0e29273b1d2   # reference: Global Seagrass 10m Sentinel-2 by EEZ
```

1. **Discover products.** Filter with `datasetId`, `geometriesId`, `indicatorId`, `productIds`,
   `search`, `hasRun`.

   ```bash
   curl -sS "$B/product?page=1&size=50&sort=name&order=asc" \
     | jq '.data | {totalCount, pageCount, products: [.data[] | {id, name, visibility, mainRunId}]}'
   ```

   List items already embed `mainRun`, but treat the list as discovery only and resolve each product
   you use in step 2.

2. **Resolve identity and version.** `product.id` is the stable identity; `mainRunId` is the
   current version.

   ```bash
   curl -sS "$B/product/$P" | jq '.data | {
     id, name, visibility, mainRunId,
     geometries: .geometries.id,
     run: .mainRun | {id, imageTag, imageCode, dataUrl, provenanceUrl,
                      datasetRunId: .datasetRun.id,
                      geometriesRunId: .geometriesRun.id,
                      provenanceGeometriesRunId: .provenanceJson.geometriesRunId,
                      timePoints: .outputSummary.timePoints,
                      outputCount: .outputSummary.outputCount,
                      indicators: [.outputSummary.indicators[].indicator | {id, name, unit}]}}'
   ```

   `mainRun.outputSummary` tells you the time points, indicators and units before you fetch any
   values. `mainRun.workflowDag` (also inside `provenanceJson`) lists the processing steps.

3. **List boundaries (attributes, no geometry).**

   ```bash
   G=$(curl -sS "$B/product/$P" | jq -r '.data.mainRun.geometriesRun.id')
   curl -sS "$B/geometries-run/$G/outputs?page=1&size=100&sort=name&order=asc" \
     | jq '.data | {totalCount, pageCount, first: .data[0] | {id, name, properties}}'
   ```

   `geometryOutput.id` is the identity of a boundary within that geometries run. `properties` holds the
   source attributes (for the reference EEZ run: `UNION`, `ISO_TER1`, `MRGID_EEZ`, `AREA_KM2`, …).

4. **Fetch values.** Use the export endpoint with server-side filters. Each filter may repeat.
   `timePoint` must be a full ISO date-time.

   ```bash
   R=$(curl -sS "$B/product/$P" | jq -r '.data.mainRunId')
   curl -sS -G "$B/product-run/$R/outputs/export" \
     --data-urlencode "indicatorId=sum-seagrass-area" \
     --data-urlencode "geometryOutputId=<geometry-output-id>" \
     --data-urlencode "timePoint=2024-01-01T00:00:00.000Z" \
     | jq '.data.data'
   ```

   Rows are `{id, indicatorId, indicatorName, indicatorType, timePoint, geometryOutputId,
   geometryOutputName, value}`. Units come from the indicator (step 2 or step 6). Unfiltered exports
   return every row of the run: about 0.2 MB for the reference seagrass product, about 1 MB for the
   reference mangrove product. Filter per boundary for interactive use. Use the paginated
   `GET /product-run/{id}/outputs?page&size&sort=name&order=asc` only if you need bounding-box filters
   (`boundsMinX`, `boundsMinY`, `boundsMaxX`, `boundsMaxY`).

5. **Fetch shapes (optional).**

   ```bash
   # GeoJSON for selected boundaries (unpaginated; always filter on large runs)
   curl -sS -G "$B/geometries-run/$G/outputs/export" --data-urlencode "geometryOutputIds=<geometry-output-id>" \
     | jq '{type: "FeatureCollection",
            features: [.data.data[] | {type: "Feature", id, properties: ((.properties // {}) + {name}), geometry}]}' \
     > boundaries.geojson

   # One boundary with its geometry and parent run
   curl -sS "$B/geometry-output/<geometry-output-id>" | jq '.data | {id, name, geometriesRun: .geometriesRun.id, type: .geometry.type}'

   # Mapbox Vector Tiles for a map layer (binary, content type application/vnd.mapbox-vector-tile)
   curl -sS -o tile.mvt "$B/geometries-run/$G/outputs/mvt/2/3/2"
   ```

   The export is **not** a FeatureCollection; it is the usual envelope with `data.data[] = {id, name,
   properties, geometry}`. The `jq` above converts it. A world-level tile (`/mvt/0/0/0`) of the
   reference EEZ run is about 190 KB.

6. **Indicator registry (optional, cache for a day).**

   ```bash
   curl -sS "$B/indicator?type=all&size=100&sort=name&order=asc" | jq '[.data.data[] | {id, name, unit, type}]'
   ```

   `type` is `measure`, `derived` or `all`. Prefer the indicators listed in the run's
   `outputSummary`; the registry also contains indicators the product does not have.

## 4. Versioning: follow the main run or pin runs

A product's `mainRunId` moves when the deployment's operators promote a new run
(`POST /product-run/{id}/set-as-main-run`). Runs themselves are immutable. Choose one strategy per
use and write it down.

| Strategy | Do | Use for |
|---|---|---|
| **Follow the main run** | Resolve `mainRunId` on every cache refresh. Compute a fingerprint of the `(productId, mainRunId)` pairs you depend on, e.g. `sha256(sorted("productId:mainRunId") joined by "|")[:24]`. Put the fingerprint in cache keys and client requests; when it changes, rebuild everything derived from those runs. | Live dashboards that should always show current data |
| **Pin runs** | Store explicit `productRunId` (and `geometriesRunId`) values in configuration and call `/product-run/{runId}/…` directly. Check periodically whether `mainRunId` has moved and decide whether to adopt it. | Publications, reports, reproducible analyses, anything cited |

Whichever you choose:

1. Record the run ids you actually read with every saved, exported or published result: `productId`,
   `productRunId`, `geometriesRunId`, `datasetRunId`, the indicator ids, the time points and the
   retrieval time. A result without run ids cannot be reproduced.
2. Treat `geometryOutput.id` as valid only within its geometries run. If a product moves to a new
   geometries run, boundary ids may change. Store the geometries run id next to any stored boundary
   id, and do not build permanent URLs on boundary ids alone without a migration plan.
3. Run consistency checks before you join anything:
   - `product.geometries.id == product.mainRun.geometriesRun.geometries.id`
   - `product.mainRun.provenanceJson.geometriesRunId == product.mainRun.geometriesRun.id`
   - every product you combine by boundary shares the **same** `mainRun.geometriesRun.id`
     (on the reference deployment, all five EEZ products shared one geometries run on 2026-11-24)
   - a boundary you fetch by id belongs to the geometries run you expect (`geometryOutput.geometriesRun.id`)
4. Re-check any reference data you derived offline (lookups, coverage lists, area tables) against the
   current `mainRunId` and `geometriesRun.id`, and fail or warn when they differ.
5. Products are identities, but new products appear (for example the reference deployment has both
   `Global Mangrove Watch v3` and `v4` products). Decide whether your app discovers products at run time
   or hard-codes them, and monitor for the second case.

## 5. Caching, rate limits and retries

Limits (verified in code):

| Limit | Value | Where |
|---|---|---|
| Per client IP | 50 requests per second, all routes, in memory per server process, keyed on `x-forwarded-for` | `csdr-cloud-spatial-app/apps/server/src/middlewares/rate-limiter.ts` |
| Per API key | 10,000 requests per hour | `csdr-cloud-spatial-app/apps/server/src/lib/auth/better-auth-config.ts` |
| Over limit | HTTP 429 `Too many requests`; no `Retry-After` header is sent | same |

Rules:

1. Put a shared cache in front of the API: a CDN with `Cache-Control: public, s-maxage=<seconds>` on your
   own façade responses, or a build-time snapshot. Every user of a server-side app shares that
   server's egress IP and therefore one 50 requests/s budget.
2. Suggested freshness: product and main-run lookups 5–15 minutes; boundary lists, indicator registry
   and geometries runs 1 day (they change only with a new run); values keyed by run id can be cached
   indefinitely, because runs are immutable.
3. Keep cache keys canonical and low-cardinality: fixed parameter order, no free-form query strings,
   reject unknown parameters.
4. Coalesce identical concurrent upstream requests (one in-flight promise per URL).
5. Retry only 408, 429 and 5xx and network errors. Use exponential backoff with jitter, a small
   attempt limit (3–4) and a total time budget. Honour `Retry-After` if present. Do not retry 4xx
   otherwise; a 404 usually means a visibility change, not a transient fault.
6. Fetch in parallel with a small concurrency limit (for example 4–8), not unbounded `Promise.all`
   over hundreds of boundaries.
7. Decide explicitly what happens when the API is down: fail visibly, or serve the last known good
   copy with its retrieval time and run ids. Never show cached figures without saying so.

## 6. Browser or server

The API sends CORS headers only for origins in the deployment's `TRUSTED_ORIGINS` list
(`csdr-cloud-spatial-app/apps/server/src/app.ts`). The allowed request headers are `Content-Type`,
`Authorization`, `x-sdf-active-organization-id`, `x-csdr-active-organization-id` and
`x-organization-id`. `x-api-key` is **not** allowed, so a browser cannot send a key cross-origin
even if you wanted it to. A preflight from an untrusted origin gets no `Access-Control-Allow-Origin`
(verified 2026-11-24).

| Pattern | When | Requirements |
|---|---|---|
| Browser calls the API directly | Anonymous reads of `global`/`public` data | Ask the deployment operator to add your origin to `TRUSTED_ORIGINS`. No key. |
| Server-side façade (recommended) | Any key use; any production app; anything that needs caching | A narrow set of your own endpoints that call the API server-side, validate responses, add `Cache-Control`, and keep any key in server configuration. The browser calls only your origin. |
| Build-time snapshot | Static sites | Fetch at build time on CI; no runtime calls at all. |

## 7. Visibility is a runtime dependency

An anonymous consumer works only while every resource it reads is non-private: the product, the
geometries (for boundary calls) and the dataset (for dataset calls). One visibility change upstream
turns your calls into 404s. Build a monitor that runs on a schedule (CI cron or a scheduled function)
and fails loudly:

1. For each product you depend on: `GET /product/{id}` returns 200 and `visibility` is `global` or
   `public`.
2. `mainRunId` equals the value you expect, or the change is reported (not necessarily an error).
3. `mainRun.outputSummary.timePoints` has the expected count, and the indicator ids you use are listed.
4. `GET /geometries-run/{geometriesRunId}/outputs?page=1&size=1` returns 200 and `totalCount` is as expected.
5. One filtered export per product returns rows, and a few headline totals agree with expected values
   within a tolerance.
6. Send every request anonymously, the same way production does.

## 8. Provenance and attribution

1. Link every figure back to the deployment's console. These pages are readable without signing in
   for `public`/`global` resources:
   - `https://<app-host>/console/product/{productId}`: the product; its main run changes over time.
   - `https://<app-host>/console/product/run/{productRunId}`: the exact run (preferred for citations).
   - `https://<app-host>/console/geometries/run/{geometriesRunId}`: the boundary set version.
   - `https://<app-host>/console/dataset/run/{datasetRunId}`: the source data version.
2. Carry these run fields into every export (CSV header block, PDF appendix, JSON metadata):
   `productRunId`, `imageTag` (container image), `imageCode` (link to the toolkit source at the exact
   commit), `dataUrl`, `provenanceUrl`, `workflowDag` (also in `provenanceJson.workflowDag`), plus
   `retrievedAt`.
3. Cite the upstream data sources and boundary sources named in the dataset and geometries metadata,
   with their own licences. The SDF computes summaries; it does not own the source data.
4. Say what the values are: the indicator name and unit, and that they are model or remote-sensing
   derived where that applies.

How these fields are produced is described in the [processing toolkit](../10-components/processing-toolkit.md)
documentation and under [processing](../30-processing/).

## 9. API or files in the bucket

Each run's `dataUrl` (and `provenanceUrl`, and for geometries and dataset runs `dataPmtilesUrl`)
points at files in the deployment's public data bucket, e.g.
`s3://<data-bucket>/products/<product>/<version>/runs/<runId>/…parquet`. The reference bucket allows
anonymous HTTPS reads at `https://<data-bucket>.s3.amazonaws.com/<key>` (verified 2026-11-24; a
cross-origin browser request did not receive CORS headers, so read these from a server or notebook).

| Need | Use |
|---|---|
| Which run is current; provenance; a few values per boundary | API |
| All values of a run for analysis | API export, or the run's parquet `dataUrl` |
| Full-resolution boundaries, spatial joins | Geometries run `dataUrl` (GeoParquet) |
| A high-traffic map layer | Geometries run `dataPmtilesUrl` (PMTiles), served through your own CDN, or `/outputs/mvt` behind your cache |
| Source rasters or vectors | Dataset run `dataUrl` |

Always resolve file URLs from the current run through the API (`/product/{id}` →
`mainRun.dataUrl`, `mainRun.geometriesRun.dataUrl`, `mainRun.geometriesRun.dataPmtilesUrl`). Do not
hard-code bucket paths: the path contains the run id and changes with every new main run.

## 10. Static site or live app

| | Static site (GitHub Pages, Quarto, Observable, a docs site) | Live app (SSR, serverless, container) |
|---|---|---|
| When it calls the API | At build time, on CI | At request time, through a façade |
| Freshness | Rebuild on a schedule, or when the monitor reports a new `mainRunId` | Cache TTL of minutes; key on the run fingerprint |
| Load on the API | One burst per build | Bounded by your CDN hit rate |
| Must record | `retrievedAt`, all run ids, API version (`/api/v0/version`) on the page and in downloads | Same, per response |
| Outage behaviour | Keeps serving the last build | Your decision (§5 rule 7) |
| Keys | Can use a CI secret for non-public data, but the published output is then public | Server-side only |

A notebook is a static consumer: record the run ids in its output cells.

## 11. Checklist

- [ ] Base URL comes from configuration (`SDF_BASE_URL`), not literals scattered through the code.
- [ ] Anonymous by default; any key is server-side only and never logged.
- [ ] Every list call sets `page`, `size` and `sort`, loops on `pageCount`, de-duplicates and checks `totalCount`.
- [ ] Values come from `/product-run/{runId}/outputs/export` with `indicatorId` and `geometryOutputId` filters.
- [ ] Product identity is `product.id`; version is `mainRunId`; strategy (follow or pin) is documented.
- [ ] Consistency checks: shared geometries run across joined products; provenance run ids agree.
- [ ] Run ids, image tag, image code, data URL, workflow DAG and retrieval time travel with every saved or exported result.
- [ ] Shared cache in front of the API; requests coalesced; concurrency limited.
- [ ] Retries only on 408, 429, 5xx and network errors, with backoff, jitter and a budget.
- [ ] Monitor for visibility, main-run and data regressions runs on a schedule.
- [ ] Console links (prefer run pages) and upstream source citations shown next to figures.
- [ ] Bucket file URLs resolved from the current run, never hard-coded.
- [ ] Outage behaviour decided and visible to users.

## Related

- [Downstream applications overview](README.md)
- [Worked example: Global Ocean Accounts Dashboard](example-ocean-accounts-dashboard.md)
- [Example clients and OpenAPI snapshot](../../examples/downstream/README.md)
- [API and data contract](../40-app-customisation/api-and-data-contract.md)
- [Web app component](../10-components/web-app.md)
- [Processing toolkit component](../10-components/processing-toolkit.md)
- [Processing](../30-processing/)
- [Deployment](../20-deployment/)
