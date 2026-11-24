# API and data contract

**Purpose:** The stable contract between the app API and its clients (the processing toolkit,
notebooks, downstream apps) that every fork and every deployment must preserve, stated as rules
with exact shapes.

**Read this when:** you change anything under `apps/server` or `packages/schemas` in a fork, you
write a client that registers or reads runs, or you need to know whether a change is breaking.

Checked 2026-11 against `csdr-cloud-spatial-app@580f2c2` (v0.3.3) and the live OpenAPI document
`examples/downstream/openapi-reference-0.3.3.json`. Paths are relative to
`csdr-cloud-spatial-app` unless they start with `csdr-cloud-spatial/`. The OpenAPI document at
`GET /api/v0/doc` is the machine-readable form of this contract; where this page and the code
disagree, the code wins and this page should be fixed.

---

## 1. Base, transport and headers

| Rule | Value |
|---|---|
| C1. Base path | `/api/v0`, served on the **same origin** as the web app (`https://<app-host>/api/v0/...`). A proxy must not rewrite the path. |
| C2. Content type | JSON (`Content-Type: application/json`), except `POST /geometry-output/import` and `POST /product-output/import` (multipart). |
| C3. API key header | `x-api-key: <api-key>` |
| C4. Organization header | `x-sdf-active-organization-id: <org-id>`. Also accepted: `x-csdr-active-organization-id`, `x-organization-id`. Fallback when absent: persisted session active organization, then first membership. |
| C5. Request id | `x-request-id` is echoed by the request logger. |
| C6. Body limits | 25 MB JSON, 250 MB multipart (by `content-length`). |
| C7. Rate limits | 50 req/s per forwarded client IP; 10,000 req/hour per API key. 429 on excess. |
| C8. Auth API | Better Auth under `/api/auth/*` (outside `/api/v0`). |

A fork may add headers. It must not rename or stop accepting C3 or C4.

## 2. Response envelope

Every `/api/v0` response is a JSON object:

```json
{
  "statusCode": 200,
  "message": "OK",
  "description": null,
  "data": {}
}
```

| Rule | Detail (`apps/server/src/lib/response.ts`, `lib/openapi.ts`, `lib/error.ts`, `app.ts` `onError`) |
|---|---|
| E1. Success | `statusCode` equals the HTTP status (200, or 201 for creates); `message` is `"OK"` or an action message (e.g. `"Dataset run deleted"`); payload in `data`. |
| E2. Application errors | `{statusCode, message, description, data}` with `data` usually `null`. `description` carries the human-readable reason (e.g. "PMTiles URL origin is not allowed."). |
| E3. Validation errors | HTTP 422, `message: "Validation Error"`, `data.issues: [{path, message, code}]`. Known issue: the code sends `path` as a dot-joined string (`"outputs.0.name"`, or `"(root)"`), while the OpenAPI schema declares an array. Clients should accept both. |
| E4. Unhandled errors | HTTP 500, `message: "Internal Server Error"`, `data: null` in production (stack only in development). |
| E5. Unknown route | HTTP 404 with a message pointing at `/api/v0/scalar`. |
| E6. Better Auth errors | Better Auth's own body plus `statusCode`. |

Status codes in use: 200, 201, 400, 401, 403 (permission or 2FA), 404, 422, 429, 500, 503
(readiness only).

## 3. Pagination and listing

| Rule | Detail (`packages/schemas/src/crud.ts` `baseQuerySchema`, `apps/server/src/utils/query.ts`) |
|---|---|
| P1. Parameters | `page` (1-based, positive; default 1), `size` (default 10 when absent or ≤ 0), `search`, `sort`, `order` (`asc`/`desc`). Resource-specific filters are added per route (e.g. `boundsMinX/MinY/MaxX/MaxY`, `datasetIds`, `indicatorId`, `timePoint`). |
| P2. `size` cap | No cap on most lists; `GET /data-library` caps `size` at 100. |
| P3. Response | `data: {pageCount, totalCount, data: [...]}` |
| P4. Export | `GET /geometries-run/{id}/outputs/export` and `GET /product-run/{id}/outputs/export` are **unpaginated**: `data: {data: [...]}`, filterable by `geometryOutputIds` / `indicatorId`, `geometryOutputId`, `timePoint`. |
| P5. Run lists | There is no `GET /dataset-run`; list runs with `GET /dataset/{id}/runs` (same for geometries, product). |

```json
{
  "statusCode": 200,
  "message": "OK",
  "data": { "pageCount": 3, "totalCount": 25, "data": [ { "id": "..." } ] }
}
```

## 4. Run create schemas (what the toolkit posts)

All run creates share these optional fields (`baseCreateRunResourceSchema` in
`packages/schemas/src/crud.ts`):

| Field | Type | Notes |
|---|---|---|
| `id` | string | Optional client-supplied id (§6). |
| `name` | string | Optional; defaults to a random UUID. |
| `description` | string \| null | |
| `metadata` | any JSON | Free-form; returned, not rendered. |
| `imageCode` | string | Processing image repository (toolkit: `IMAGE_REPO`). |
| `imageTag` | string | Processing image tag (toolkit: `IMAGE_TAG`). |
| `provenanceJson` | any JSON | Full provenance document (the toolkit sends its whole provenance dict). |
| `provenanceUrl` | string | Usually `s3://<data-bucket>/<prefix>/<file>.provenance.json`. Not fetched by the app. |
| `dataUrl` | string | `s3://` or `https://`; see [Connecting the app to data](../20-deployment/connecting-the-app-to-data.md). |
| `dataType` | enum | Restricted per run type (below). |
| `dataSize` | integer | Bytes. |
| `dataEtag` | string | ETag without quotes. |
| `workflowDag` | array \| null | Steps: `{label, order, inputs?, outputs?, source?: {file?, line?, github?, function?}, command?, completed_at?}` |
| `workflowDagSimple` | object \| null | `{description, inputs: (string \| {description, type: "dataset"\|"geometry", run_id})[], methods: string[], outputs: string[], indicators?: [{description, indicator_id, product_run_id}]}` |

Per run type:

| Endpoint | Required | Extra fields | `dataType` |
|---|---|---|---|
| `POST /api/v0/dataset-run` | `datasetId` | `dataPmtilesUrl`, `bounds: {minX, minY, maxX, maxY}` (min < max) | `parquet`, `geoparquet`, `stac-geoparquet`, `zarr` |
| `POST /api/v0/geometries-run` | `geometriesId` | `dataPmtilesUrl` | `geoparquet` |
| `POST /api/v0/product-run` | `productId` | `datasetRunId`, `geometriesRunId` | `parquet` |

Rules:

- R1. Unknown keys are stripped, not rejected. A fork may add optional fields; it must not make
  an existing optional field required or narrow an enum.
- R2. `dataPmtilesUrl` must resolve to an HTTPS origin listed in `PMTILES_ALLOWED_ORIGINS` and must
  not be a local/private host; otherwise 422 and no run is created.
- R3. A product run's `datasetRunId` / `geometriesRunId` must belong to the product's `datasetId`
  / `geometriesId`.
- R4. The parent must be in the caller's active organization (§7).
- R5. `PATCH` on runs accepts only `name`, `description` (+ `bounds` for dataset runs, + `mapConfig`
  for product runs). URLs and provenance are immutable after create.
- R6. Success: 201 with the full run in `data` (`DatasetRunFull`, `GeometriesRunBase`,
  `ProductRunFull` in OpenAPI).

Example (dataset run, as the toolkit sends it after its key renaming):

```json
{
  "datasetId": "<dataset-id>",
  "dataType": "geoparquet",
  "dataUrl": "s3://<data-bucket>/datasets/<name>/<version>/<file>.parquet",
  "dataPmtilesUrl": "s3://<data-bucket>/datasets/<name>/<version>/<file>.pmtiles",
  "dataSize": 123456,
  "dataEtag": "<etag-without-quotes>",
  "description": "<description>",
  "imageCode": "<image-repository>",
  "imageTag": "<image-tag>",
  "provenanceUrl": "s3://<data-bucket>/datasets/<name>/<version>/<file>.parquet.provenance.json",
  "workflowDag": [{ "label": "convert", "order": 1, "command": "csdr ...", "completed_at": "2026-11-01T00:00:00Z" }],
  "workflowDagSimple": { "description": "<text>", "inputs": ["<source>"], "methods": ["<method>"], "outputs": ["<output>"] },
  "provenanceJson": { "id": "<dataset-id>", "dataUrl": "s3://...", "...": "..." }
}
```

Values are illustrative. The toolkit builds the body in `csdr-cloud-spatial/csdr/provenance.py`:
`imageCode` and `imageTag` come from the `IMAGE_REPO` and `IMAGE_TAG` environment variables (the
toolkit refuses to build provenance when either is unset or `unknown`), and `provenanceUrl` is the
output store URL plus `<file>.provenance.json`.

## 5. Bulk output schemas

`POST /api/v0/geometry-output/bulk`:

```json
{
  "geometriesRunId": "<geometries-run-id>",
  "outputs": [
    {
      "id": "<optional-id>",
      "name": "<unique-within-run>",
      "description": null,
      "metadata": null,
      "properties": { "any": "json" },
      "geometry": { "type": "MultiPolygon", "coordinates": [[[[0, 0], [1, 0], [1, 1], [0, 0]]]] }
    }
  ]
}
```

| Rule | Detail |
|---|---|
| B1. Geometry | GeoJSON `Polygon` or `MultiPolygon` (optional `bbox`), or `{ "wkb": "<base64>" }`. EPSG:4326. Stored as MultiPolygon. |
| B2. Names | `name` unique per geometries run. |
| B3. Response | 201, `data: GeometryOutputFull[]`. |

`POST /api/v0/product-output/bulk` (one indicator and one time point per request):

```json
{
  "productRunId": "<product-run-id>",
  "indicatorId": "<measured-indicator-id>",
  "timePoint": "2025-01-01T00:00:00Z",
  "outputs": [
    { "geometryOutputId": "<geometry-output-id>", "value": 12.5, "id": "<optional-id>" }
  ]
}
```

| Rule | Detail |
|---|---|
| B4. Preconditions | The product run has a `geometriesRunId`; every `geometryOutputId` belongs to it; the indicator is readable. |
| B5. Uniqueness | One value per run + indicator + derived indicator + `timePoint` + geometry output. |
| B6. Size | Keep each body under 25 MB; split large batches. |
| B7. No delete | There is no `DELETE /product-output/{id}`; delete the run to remove outputs. |

## 6. IDs

| Rule | Detail (`apps/server/src/schemas/util.ts` `createPayload`) |
|---|---|
| I1. Client ids | Every create accepts an optional `id` (string). If absent or empty, the server generates a UUID. |
| I2. No upsert | Posting an `id` that exists fails with a primary-key violation, returned as **500** (not 409). Clients must check with `GET` first or use new ids. |
| I3. Toolkit | Geometries and product runs carry the toolkit's run id; dataset runs never do, so each dataset registration creates a new run. |
| I4. Stability | Ids are opaque strings. Do not encode meaning in them that the UI depends on. |

## 7. Visibility and access

| Rule | Detail (`docs/requirements/access-control.md`) |
|---|---|
| V1. Values | `private` (owning organization only), `public` (readable by anyone with the id; anonymous only if `ACCESS_CONTROL_ALLOW_ANONYMOUS_PUBLIC=true`), `global` (public and listed across organizations and in the data library). |
| V2. Default | New top-level resources are `private`. |
| V3. Change | `PATCH /api/v0/<type>/{id}/visibility` with `{"visibility": "private" \| "public" \| "global"}`. `GET .../visibility-impact` previews dependents. `org_admin` may switch `private`↔`public`; only `super_admin` may move into or out of `global`. |
| V4. Dependencies | A resource cannot become `public`/`global` while an upstream dependency is `private`. A product additionally needs a main run with an output summary. |
| V5. Inheritance | Runs and outputs inherit their parent's visibility. |
| V6. Writes | Writes require `org_admin` or `super_admin` in the resource's organization, the resource in the active organization, and 2FA on the user when `NODE_ENV=production` (403 otherwise). |

## 8. Main run

| Rule | Detail |
|---|---|
| M1. Pointer | `mainRunId` on `dataset`, `geometries`, `product` marks the "latest version". |
| M2. Set | `POST /api/v0/<dataset\|geometries\|product>-run/{id}/set-as-main-run` (no body). Returns 200 with the run. There is no unset; replace by setting another run. |
| M3. Status | `deriveRunStatus()` (`packages/schemas/src/crud.ts`): `latest` = main run; `draft` = no main run yet or created after it; `previous` = otherwise. |
| M4. Delete | Deleting the main run returns 400; set another main run first. |
| M5. Dependents | Data-library bounds filtering and product public-visibility checks use the main run only. |
| M6. Summary | `POST /api/v0/product-run/{id}/refresh-summary` builds `product_output_summary`; it is not automatic. Call it after writing product outputs. |

## 9. Health endpoints

| Endpoint | 200 body `data` | Failure |
|---|---|---|
| `GET /api/v0/healthcheck` | `{message: "OK", build: {name, version, commit, buildTime, image, environment}}` | 500 |
| `GET /api/v0/readiness` | `{status: "ready", checks: {database: "ok"}, build}` | 503 with `status: "not_ready"`, `database: "failed"` |
| `GET /api/v0/version` | `{name, version, commit, buildTime, image, environment, databaseMigrationCount}` | 500 |

Probes, dashboards and deployment checks depend on these paths and fields. Keep them.

## 10. Compatibility tests

Run these against a fork (or a new deployment) before release. Use a disposable organization.

1. **Contract diff.** Fetch `GET https://<app-host>/api/v0/doc` from the fork and compare it with
   `examples/downstream/openapi-reference-0.3.3.json` (or the upstream version you track). No
   path, method, required field, enum value or response field may disappear. Additions are fine.

   ```bash
   curl -s https://<app-host>/api/v0/doc > fork-openapi.json
   python3 -I - <<'EOF'
   import json
   ref = json.load(open("examples/downstream/openapi-reference-0.3.3.json"))
   new = json.load(open("fork-openapi.json"))
   for path, ops in ref["paths"].items():
       for method in ops:
           if path not in new["paths"] or method not in new["paths"][path]:
               print("MISSING", method.upper(), path)
   EOF
   ```

2. **Toolkit registration sequence.** With a key whose owner is `org_admin` with 2FA, create a
   dataset, geometries, measured indicator and product in the console (or by API), then run the
   toolkit's registration against the fork (`CSDR_API_HOSTNAME=https://<app-host>`,
   `CSDR_API_KEY=<api-key>`), exercising exactly the five endpoints it uses:
   `POST /dataset-run`, `POST /geometries-run`, `POST /geometry-output/bulk`, `POST /product-run`,
   `POST /product-output/bulk`. Expect 201 for each. Then call `set-as-main-run` and
   `refresh-summary` and confirm the product chart renders. Procedure:
   [Running a workflow](../30-processing/running-a-workflow.md).
3. **Negative cases.** A `dataPmtilesUrl` from a non-listed origin returns 422; re-posting the
   same geometries run id returns 500 (documented behaviour, see I2); a key whose owner lacks 2FA
   returns 403 in production mode.
4. **Public notebooks.** Run `csdr-cloud-spatial/notebooks/sdf-public-api-demo.ipynb` against the
   fork: set `API_BASE_URL = "https://<app-host>"`, optionally `SDF_API_KEY`, and set
   `TARGET_DATASET_NAME` / `TARGET_GEOMETRY_NAME` to resources that exist and are readable on the
   fork. It exercises the read side a downstream client uses: `GET /dataset`, `/geometries`,
   `/dataset/{id}`, `/geometries/{id}`, `/product?datasetId=&geometriesId=`, `/product/{id}`
   (including `mainRun.outputSummary`) and `/product-run/{id}/outputs/export`. It therefore also
   checks that a main run and output summary exist. `csdr-cloud-spatial/notebooks/API_Examples.ipynb`
   has further examples.
5. **Data loading.** Open a registered `geoparquet` + PMTiles run and a `stac-geoparquet` run in
   the fork's UI: [Connecting the app to data §10](../20-deployment/connecting-the-app-to-data.md#10-verification-checklist).
6. **Health.** `healthcheck`, `readiness` and `version` return the fields in §9.

`API_Examples.ipynb` was not reviewed for this page; run it and check it finishes without errors.

## Related

- [Web app](../10-components/web-app.md)
- [Customising the interface](customising-the-interface.md)
- [Data model](../00-overview/data-model.md)
- [Processing toolkit](../10-components/processing-toolkit.md)
- [Publishing workflows with provenance](../30-processing/publishing-workflows-with-provenance.md)
- [Building on the API](../50-downstream/building-on-the-api.md)
- [Reference OpenAPI document](../../examples/downstream/openapi-reference-0.3.3.json)
