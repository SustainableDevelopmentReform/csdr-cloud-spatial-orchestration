# Component: web app and API (`csdr-cloud-spatial-app`)

**Purpose:** Reference for the public web app and API: what it is, how it is wired, every
environment variable, the data model, the API surface, how machine clients authenticate, what the
processing toolkit relies on, and how to deploy it.

**Read this when:** you deploy, configure, debug or fork the app, or write a client that registers
runs or reads data through the API.

Checked 2026-11 against `csdr-cloud-spatial-app@580f2c2` (tag `v0.3.3`; every `package.json` is
`0.3.3`) and the live OpenAPI document of the public reference deployment
(`examples/downstream/openapi-reference-0.3.3.json`). Paths are relative to the root of
`csdr-cloud-spatial-app` unless they start with `csdr-cloud-spatial/`. Line numbers drift; file
paths are the stable reference.

---

## 1. What it is

`csdr-cloud-spatial-app` is the "Spatial Data Framework" console and API. It **receives** the
results of processing runs (it does not orchestrate processing), stores their metadata, outputs
and lineage in PostGIS, and lets people browse, chart, report and publish them.

| Part | Implementation | Location |
|---|---|---|
| Monorepo | pnpm workspaces + turbo | `package.json`, `pnpm-workspace.yaml`, `turbo.json` |
| Web console | Next.js 15 App Router, `output: 'standalone'`; TanStack Query; MapLibre; deck.gl (COG layer); `pmtiles`; `parquet-wasm` + Apache Arrow | `apps/web` |
| API | Hono on `@hono/node-server` with `@hono/zod-openapi`, base path `/api/v0` | `apps/server` |
| Database | PostgreSQL + PostGIS + `pg_trgm`, Drizzle ORM, forward-only SQL migrations `0000`–`0041` | `apps/server/src/schemas/db.ts`, `apps/server/drizzle/` |
| Auth | Better Auth 1.5.4 with admin, twoFactor, apiKey, organization and anonymous plugins | `apps/server/src/lib/auth/` |
| Shared contracts | Zod request/response schemas | `packages/schemas` |
| Chart definitions | Persisted chart JSON schemas | `packages/plot` |
| UI kit | shadcn/Tailwind primitives and theme tokens | `packages/ui` |

The README states the project began as a fork of another open-source starter (`readme.md`).

## 2. Architecture and runtime topology

```mermaid
flowchart LR
  B[Browser] -- "https://app-host/*" --> P[Reverse proxy / Ingress]
  P -- "/api/* (no rewrite)" --> API[API :4000<br/>Hono]
  P -- "everything else" --> WEB[Web :3000<br/>Next.js]
  WEB -- "server-side session lookup<br/>INTERNAL_BACKEND_URL" --> API
  API --> DB[(PostgreSQL + PostGIS)]
  API -- "report PDFs only" --> RS[(S3: S3_BUCKET_NAME)]
  API --> SMTP[SMTP]
  API -- "launches" --> CH[Chromium<br/>renders APP_URL/report/:id/print]
  CH -- "hairpin" --> P
  B -- "GET with Range (anonymous, CORS)" --> DS[(Object storage:<br/>data bucket)]
  T[Processing toolkit<br/>csdr CLI] -- "x-api-key POST /api/v0/*-run" --> P
  T -- "writes data + provenance JSON" --> DS
```

| Component | Facts | Source |
|---|---|---|
| Web (:3000) | Root layout is `force-dynamic`, so env vars are read at runtime, not at build time. `APP_URL`, the API base URL and `MAP_STYLE_URL` reach client code through `ConfigContext`. | `apps/web/app/layout.tsx`, `apps/web/components/providers.tsx` |
| API (:4000) | Listens on `PORT` (default 4000). Exits at startup if the database is unreachable. On SIGTERM/SIGINT it shuts down with a 10 s forced timeout. | `apps/server/src/index.ts` |
| Database | Migrations create the `postgis` and `pg_trgm` extensions, so the migrating role must be allowed to create extensions. | `apps/server/drizzle/0015_curved_wendigo.sql`, `0025_hesitant_christian_walker.sql` |
| Object storage (server) | The server uses S3 **only for published report PDFs** (key `reports/<reportId>/published.pdf`). It never reads or proxies run data. | `apps/server/src/lib/s3.ts`, `apps/server/src/lib/report-pdf-storage.ts` |
| Object storage (browser) | The browser fetches run data files directly. See [Connecting the app to data](../20-deployment/connecting-the-app-to-data.md). | `apps/web/app/console/dataset/_components/dataset-run-map.tsx` |
| SMTP | nodemailer when `AUTH_EMAIL_MODE=smtp`; otherwise emails are written to the log. Covers verification, password reset, OTP and invitation emails. | `apps/server/src/lib/auth/email.tsx`, `apps/server/src/emails/` |
| PDF rendering | The **API process** launches Chromium (playwright-core) and opens `${APP_URL}/report/<id>/print` with the caller's cookies. It aborts any request whose origin is not `APP_URL`, `INTERNAL_FRONTEND_URL`, `INTERNAL_BACKEND_URL`, `MAP_STYLE_URL`, `api.protomaps.com`, `protomaps.github.io` or a `PMTILES_ALLOWED_ORIGINS` entry. The API container must therefore reach its own public `APP_URL`. | `apps/server/src/lib/report-pdf.ts` |
| Basemap | Protomaps hosted style. `MAP_STYLE_URL` is honoured by the geometries map but **not** by the dataset map, which hard-codes the style URL. | `apps/web/app/console/geometries/_components/map-viewer.tsx`, `apps/web/app/console/dataset/_components/dataset-run-map.tsx` |

**Request flow.** Page → feature hook (`apps/web/app/console/<feature>/_hooks.ts[x]`) → typed Hono
RPC client (`apps/web/utils/api-client.ts`, which imports `ApiRoutesType` from `@repo/server/app`)
→ API (`docs/architecture.md`). The browser's API base is `APP_URL` (same origin) unless
`DEV_USE_INTERNAL_BACKEND_URL_IN_FRONTEND=true`, in which case it is `INTERNAL_BACKEND_URL`
(`apps/web/env.ts`, `getApiBaseUrl`). Server-side session lookups from Next go to
`INTERNAL_BACKEND_URL ?? APP_URL` (`apps/web/utils/get-user-server-session.ts`).

**API middleware chain**, in order (`apps/server/src/app.ts`):

| # | Middleware | Behaviour |
|---|---|---|
| 1 | compress | Response compression |
| 2 | JSON request logger | Echoes `x-request-id` (`docs/runtime.md`) |
| 3 | CORS | `origin` = `TRUSTED_ORIGINS`; `credentials: true`; allowed headers `Content-Type`, `Authorization`, `x-sdf-active-organization-id`, `x-csdr-active-organization-id`, `x-organization-id`. `x-api-key` is **not** an allowed header, so cross-origin browser calls with an API key fail preflight. Server-to-server calls are unaffected. |
| 4 | secureHeaders | Hono default security headers |
| 5 | Rate limiter | In-memory, 50 requests per second keyed on `x-forwarded-for` (or `x-real-ip`). Skipped entirely when neither header is present (`apps/server/src/middlewares/rate-limiter.ts`). Returns 429. |
| 6 | Body limit | 25 MB for JSON, 250 MB for multipart, checked against `content-length` (`apps/server/src/middlewares/request-security.ts`) |
| 7 | CSRF | Origin check for cookie-authenticated unsafe methods against `TRUSTED_ORIGINS`. Requests carrying `x-api-key` skip it. |
| 8 | Session | Better Auth session resolution, then the request actor (user, active organization, role). API keys create a session (`enableSessionForAPIKeys: true`). |

The Better Auth API-key plugin also limits each key to **10,000 requests per hour**
(`apps/server/src/lib/auth/better-auth-config.ts`).

## 3. Environment variables

Server: `apps/server/src/env.ts`. Web: `apps/web/env.ts`. In the single-file image both processes
share the container environment.

| Variable | Default | Meaning |
|---|---|---|
| `NODE_ENV` | `development` (the Dockerfiles set `production`) | `production` switches `DATABASE_SSL_MODE` to `require`, anonymous public read to off, disables the dev MFA bypass and Better Auth `testUtils`, and hides error stacks. |
| `APP_URL` | `http://localhost:3000` | Public origin. Used for invitation links, the PDF print URL, the PDF allow-list and the browser API base. |
| `AUTH_BASE_URL` | unset | Better Auth `baseURL`. Falls back to `INTERNAL_BACKEND_URL`, then `APP_URL`. Set it to `APP_URL` behind a proxy. |
| `INTERNAL_FRONTEND_URL`, `INTERNAL_BACKEND_URL` | unset | In-container addresses. The single-file entrypoint gives the **web** process `http://localhost:3000` and `http://localhost:4000` (`docker/single-file-entrypoint.mjs`). |
| `DEV_USE_INTERNAL_BACKEND_URL_IN_FRONTEND` | `false` | Development only: the browser calls `INTERNAL_BACKEND_URL` (:4000) directly. |
| `TRUSTED_ORIGINS` | `http://localhost:3000` | Comma-separated. Used for CORS, Better Auth trusted origins and the CSRF check. |
| `PMTILES_ALLOWED_ORIGINS` | empty | Comma-separated **exact HTTPS origins** allowed in `dataPmtilesUrl` on dataset and geometries runs; also added to the PDF allow-list. Empty rejects every PMTiles URL with 422. |
| `MAP_STYLE_URL` | unset | Basemap style override (partly honoured, see §2). |
| `BETTER_AUTH_SECRET` | **required**, at least 32 characters | Session and crypto secret. Validated at import, so the migrate and seed commands also need it. |
| `DATABASE_URL` | unset | Full connection string; alternative to the discrete variables. |
| `DATABASE_HOST`, `DATABASE_PORT`, `DATABASE_USER`, `DATABASE_PASSWORD`, `DATABASE_NAME` | `localhost`, `5431`, `admin`, `admin`, `sdf-dev` | Discrete connection settings (`apps/server/src/lib/database-config.ts`). |
| `DATABASE_SCHEMA` | unset | Sets `search_path`. |
| `DATABASE_SSL_MODE` | `require` in production, otherwise `disable` | `disable`, `require` or `verify-full`. |
| `DATABASE_SSL_CA_CERT` | unset | CA bundle used with `verify-full`. |
| `S3_BUCKET_NAME` | unset | Report PDF bucket. Publishing fails with 500 when unset. |
| `AWS_REGION`, `AWS_DEFAULT_REGION` | unset | Region. Defaults to `us-east-1` when a custom endpoint is set. |
| `S3_SPACES_ENDPOINT`, `S3_SPACES_ACCESS_KEY_ID`, `S3_SPACES_SECRET_KEY`, `S3_FORCE_PATH_STYLE` | unset / `false` | S3-compatible endpoint and static keys. Without keys the AWS SDK default credential chain is used (IRSA, instance role). |
| `PDF_BROWSER_EXECUTABLE_PATH` | image sets `/usr/bin/chromium` | Chromium binary. |
| `AUTH_EMAIL_MODE` | `log` | `smtp` requires `SMTP_HOST`, `SMTP_PORT`, `EMAIL_SENDER`; username and password must be set together. |
| `SMTP_HOST`, `SMTP_PORT`, `SMTP_USERNAME`, `SMTP_PASSWORD`, `EMAIL_SENDER` | unset | Mail settings. |
| `AUTH_REQUIRE_EMAIL_VERIFICATION` | `false` | Require email verification on sign-up and sign-in. |
| `ACCESS_CONTROL_ALLOW_ANONYMOUS_PUBLIC` | `false` in production, otherwise `true` | Whether signed-out visitors can read `public` and `global` resources. Set `true` explicitly for a public explorer. |
| `ACCESS_CONTROL_ALLOW_INSECURE_DEV_MFA_BYPASS` | `false` | Skips the 2FA requirement **only when `NODE_ENV=development`** (`apps/server/src/lib/auth/request-actor.ts`). |
| `ACCESS_CONTROL_BOOTSTRAP_ORGANIZATION_ID`, `ACCESS_CONTROL_BOOTSTRAP_USER_ID` | `csdr`, `super-admin` | Passed to migrations via `set_config` for the legacy ACL backfill (`apps/server/scripts/migrate.ts`). |
| `APP_VERSION`, `APP_COMMIT`, `APP_BUILD_TIME`, `APP_IMAGE` | baked in as build args | Reported by `/api/v0/healthcheck` and `/api/v0/version`. |
| `PORT` | 4000 (API), 3000 (web) | Forced per process by the single-file entrypoint. |
| `API_PORT`, `WEB_PORT` | unset | Dev scripts only. |
| `INITIAL_USER_EMAIL`, `INITIAL_USER_NAME`, `INITIAL_USER_PASSWORD` | unset | Seed script only. |
| `EMAIL_CATCHER`, `GOOGLE_CLIENT_ID`, `GOOGLE_CLIENT_SECRET`, `GOOGLE_REDIRECT_URI` | unset | Declared but unused (the Google provider is commented out). |

The web process reads only `APP_URL`, `INTERNAL_BACKEND_URL`, `INTERNAL_FRONTEND_URL`,
`MAP_STYLE_URL`, `DEV_USE_INTERNAL_BACKEND_URL_IN_FRONTEND` and (parsed, unused)
`ACCESS_CONTROL_ALLOW_ANONYMOUS_PUBLIC`.

### Per-environment differences

| Concern | Local (`.env.example.local` + `docker-compose-dev.yml`) | Single host behind a proxy (`.env.example.caddy`, `docker/caddy/`) | Kubernetes |
|---|---|---|---|
| `APP_URL` | `http://localhost:3000` | `https://<app-host>` (the example uses `https://sdf.localhost`) | `https://<app-host>` |
| `AUTH_BASE_URL` | `http://localhost:4000` | `https://<app-host>` | `https://<app-host>` |
| `TRUSTED_ORIGINS` | `http://localhost:3000,http://localhost:4000` | `https://<app-host>` (the example also lists the localhost ports) | `https://<app-host>` |
| `DEV_USE_INTERNAL_BACKEND_URL_IN_FRONTEND` | `true` | unset (same origin via proxy) | unset |
| `INTERNAL_*_URL` | `localhost:3000` / `:4000` | `localhost:3000` / `:4000` | unset (entrypoint defaults) |
| Database | PostGIS 17 in compose on `localhost:5431`, `DATABASE_SSL_MODE=disable` | Same, a PostGIS container on the host, or a managed DB | Managed PostgreSQL (RDS), `require` or `verify-full` |
| Report S3 | SeaweedFS `http://localhost:8333`, static keys, `S3_FORCE_PATH_STYLE=true`, bucket auto-created | SeaweedFS (via `host.docker.internal:8333`) or AWS S3 with the instance role | `S3_BUCKET_NAME` + `AWS_REGION` only; no static keys; pod IAM role |
| Email | `smtp` to Mailpit `localhost:1025` (UI :8025) | Example omits `AUTH_EMAIL_MODE`, so emails are logged | `smtp` with a real relay |
| MFA | Bypass flag effective under `pnpm dev` | Bypass flag ignored: the image sets `NODE_ENV=production` | Enforced for `org_admin` and `super_admin` |
| Anonymous public read | `true` | `true` in the example | Default `false`; set `true` if needed |
| `PMTILES_ALLOWED_ORIGINS` | Commented example | **Missing** from the example | Required, e.g. `https://<data-bucket>.s3.amazonaws.com` |
| TLS / routing | None; two ports | Caddy `/api/*` → :4000, rest → :3000 (`docker/caddy/Caddyfile`, `tls internal`) | Ingress `/api` → :4000 (no rewrite), `/` → :3000 |

Ready-made files: [`examples/app/`](../../examples/app/README.md). Procedures:
[Local development](../20-deployment/local-development.md),
[Single VM](../20-deployment/single-vm.md), [AWS EKS](../20-deployment/aws-eks.md).

## 4. Data model

Source: `apps/server/src/schemas/db.ts`; diagram in `docs/model.md`; access rules in
`docs/requirements/access-control.md`. The conceptual model is in
[Data model](../00-overview/data-model.md).

**ACL resources** carry `organizationId`, `createdByUserId` and
`visibility ∈ {private, public, global}` (default `private`):

| Table | Extra columns |
|---|---|
| `dataset` | `mainRunId`, `sourceUrl`, `sourceMetadataUrl`, `style` (jsonb, raster/vector styling) |
| `geometries` (shown as "boundaries") | `mainRunId`, `sourceUrl`, `sourceMetadataUrl` |
| `product` | `mainRunId`, `datasetId`, `geometriesId` |
| `indicator_category`, `indicator`, `derived_indicator`, `report`, `dashboard` | resource-specific |

| Visibility | Meaning (`docs/requirements/access-control.md`) |
|---|---|
| `private` | Members of the owning organization only. |
| `public` | Directly readable by anyone with the link (anonymous only if `ACCESS_CONTROL_ALLOW_ANONYMOUS_PUBLIC=true`). `org_admin` can set it. |
| `global` | Readable by anyone and listed across all organizations and in the data library. Only `super_admin` can move a resource into or out of `global`. |

Runs and outputs have no ACL of their own; they inherit from the parent resource.

**Runs** ("only created for successful runs", comment in `db.ts`). Shared columns: `id`, `name`,
`description`, `metadata` (jsonb), `createdAt`, `updatedAt`, `imageCode`, `imageTag`,
`provenanceJson` (jsonb), `provenanceUrl`, `dataUrl`, `dataSize`, `dataEtag`, `workflowDag`
(jsonb), `workflowDagSimple` (jsonb).

| Table | Extra columns | `dataType` |
|---|---|---|
| `dataset_run` | `datasetId`, `dataPmtilesUrl`, `bounds` (polygon, EPSG:4326) | `parquet`, `geoparquet`, `stac-geoparquet`, `zarr` |
| `geometries_run` | `geometriesId`, `dataPmtilesUrl` | `geoparquet` |
| `product_run` | `productId`, `datasetRunId`, `geometriesRunId`, `mapConfig` (jsonb) | `parquet` |

**Outputs.**

| Table | Columns | Constraints |
|---|---|---|
| `geometry_output` | `geometriesRunId`, `name`, `properties` (jsonb), `geometry` (MultiPolygon 4326; Polygon and WKB input coerced) | `name` unique per run |
| `product_output` | `productRunId`, `geometryOutputId`, `indicatorId` or `derivedIndicatorId`, `value` (numeric), `timePoint` (timestamp) | Unique on run + indicator + derived indicator + timePoint + geometry output |

Supporting tables: `product_output_summary` (+ `_indicator`), `product_output_dependency`,
`product_run_assigned_derived_indicator` (+ dependency table), `audit_log`,
`report_indicator_usage`, `dashboard_indicator_usage`, and the Better Auth tables
(`apps/server/src/schemas/auth.ts`).

**Main run.** `mainRunId` on `dataset`, `geometries` and `product` points at the "latest
version" (UI button "Set as Latest Version"; API `POST /api/v0/<type>-run/:id/set-as-main-run`).
`deriveRunStatus()` in `packages/schemas/src/crud.ts` labels each run:

| Status | Rule |
|---|---|
| `latest` | The run is the parent's main run. |
| `draft` | The parent has no main run yet, or the run was created after the main run. |
| `previous` | Any other run. |

Consequences: a main run cannot be deleted; data-library bounds filtering uses only the main run;
a product can become `public` or `global` only if it has a main run with an output summary.

## 5. API route groups

All under `/api/v0` (mounted in `apps/server/src/app.ts`). The authoritative list is the OpenAPI
document; this table matches `openapi-reference-0.3.3.json`.

| Group | Endpoints | Notes |
|---|---|---|
| Health | `GET /healthcheck`, `GET /readiness`, `GET /version` | See §10. |
| Docs | `GET /doc` (OpenAPI 3.0 JSON), `GET /scalar` (UI) | Better Auth's own reference: `/api/auth/scalar`. Not listed in the OpenAPI paths. |
| `/data-library` | `GET /` | Unified read-only search, §7. |
| `/dataset` | `GET /`, `POST /`, `GET /:id`, `PATCH /:id`, `DELETE /:id`, `GET /:id/runs`, `GET /:id/visibility-impact`, `PATCH /:id/visibility` | |
| `/dataset-run` | `POST /`, `GET /:id`, `PATCH /:id`, `DELETE /:id`, `POST /:id/set-as-main-run` | No list route; use `/dataset/:id/runs`. `PATCH` accepts only `name`, `description`, `bounds`. |
| `/geometries` | Same shape as `/dataset` | |
| `/geometries-run` | `POST /`, `GET /:id`, `PATCH /:id`, `DELETE /:id`, `GET /:id/outputs`, `GET /:id/outputs/mvt/:z/:x/:y`, `GET /:id/outputs/export`, `POST /:id/set-as-main-run` | MVT is generated by PostGIS, layer `data`. `PATCH`: `name`, `description`. |
| `/geometry-output` | `POST /`, `POST /bulk`, `POST /import` (multipart GeoJSON), `GET /:id`, `PATCH /:id`, `DELETE /:id` | |
| `/product` | Same shape as `/dataset` | |
| `/product-run` | `POST /`, `GET /:id`, `PATCH /:id` (`name`, `description`, `mapConfig`), `DELETE /:id`, `GET /:id/outputs`, `GET /:id/outputs/export`, `GET`/`POST /:id/derived-indicators`, `DELETE /:id/derived-indicators/:assignedDerivedIndicatorId`, `POST /:id/set-as-main-run`, `POST /:id/refresh-summary`, `POST /:id/compute-derived-indicators` | |
| `/product-output` | `POST /`, `POST /bulk`, `POST /import` (multipart CSV + column mapping), `GET /:id`, `PATCH /:id` | No `DELETE`; delete the run instead. |
| `/indicator` | `GET /`, `GET /:id`, `POST /measured`, `POST /derived`, `GET`/`PATCH`/`DELETE /measured/:id` and `/derived/:id`, plus `visibility` and `visibility-impact` for each | |
| `/indicator-category` | `GET /`, `POST /`, `GET /:id`, `PATCH /:id`, `DELETE /:id`, `PATCH /:id/visibility` | |
| `/organization` | `GET /`, `POST /`, `PATCH /`, `POST /active`, `POST /add-member`, `GET /members`, `GET /invitations`, `POST /cancel-invitation`, `POST /invite`, `POST /member-role`, `POST /remove-member` | Super-admin management. Regular org operations go through Better Auth `/api/auth/organization/*`. |
| `/report` | `GET /`, `POST /`, `GET /:id`, `PATCH /:id`, `DELETE /:id`, `GET /:id/visibility-impact`, `PATCH /:id/visibility`, `GET /:id/pdf`, `POST /:id/preview-pdf`, `POST /:id/publish`, `POST /:id/duplicate` | Preview and publish need `org_admin` or `super_admin` (`apps/server/src/lib/auth/policy.ts`). |
| `/dashboard` | `GET /`, `POST /`, `GET /:id`, `PATCH /:id`, `DELETE /:id`, `GET /:id/visibility-impact`, `PATCH /:id/visibility`, `POST /:id/duplicate` | |
| `/logs` | `GET /audit`, `GET /audit/super-admin` | |
| `/api/auth/*` | Better Auth handler | API keys, 2FA, organizations, members. Outside `/api/v0`. |

Envelope, pagination, IDs and error codes are specified in
[API and data contract](../40-app-customisation/api-and-data-contract.md).

## 6. Authentication for machine clients

| Item | Rule | Source |
|---|---|---|
| Key creation | Console page `/console/me/api-keys`, optional expiry in hours. Any signed-in user can create a key; the key acts as that user. | `apps/web/app/console/me/api-keys/`, `docs/requirements/access-control.md` |
| Key header | `x-api-key: <api-key>` | `apps/server/src/app.ts` (OpenAPI scheme `ApiKeyAuth`) |
| Organization header | `x-sdf-active-organization-id: <org-id>`. Legacy names `x-csdr-active-organization-id` and `x-organization-id` are also read. | `apps/server/src/lib/auth/request-actor.ts` |
| Organization fallback | Header → the session's persisted active organization → the user's first membership. A non-super-admin who names an organization they do not belong to silently falls back to their first membership. | `request-actor.ts` |
| Write permission | Creating runs and outputs requires `org_admin` (or `super_admin`) in the owning organization **and** `twoFactorEnabled` on the key owner when `NODE_ENV=production`. The key itself is not challenged; only the owner's 2FA flag is checked. Failure: 403 "Two-factor authentication is required". | `apps/server/src/lib/auth/authorization.ts`, `request-actor.ts` (`requireMfaIfNeeded`) |
| Rate limits | 10,000 requests/hour per key; 50 req/s per forwarded client IP. Both in-memory per process. | §2 |
| OpenAPI | `GET /api/v0/doc`, `GET /api/v0/scalar` (console sidebar "API Docs"), `/api/auth/scalar` | `apps/server/src/app.ts` |

The seeded super admin has 2FA off. In a production-mode instance, enable 2FA for the user that
owns the toolkit's key before registering runs.

## 7. Data library (today)

- `GET /api/v0/data-library` runs one `UNION ALL` query over `dataset`, `geometries` (reported as
  `resourceType: "boundary"`) and `product` (`apps/server/src/lib/data-library.ts`).
- Query parameters: `search` (ILIKE + `pg_trgm` word similarity, max 200 chars), `resourceType`
  (`dataset`, `boundary`, `product`; one or many), `boundsMinX`/`MinY`/`MaxX`/`MaxY`, `sort`
  (`name`, `createdAt`, `updatedAt`, `resourceType`), `order`, `page`, `size` (≤ 100).
- Bounds filtering uses the **main run**: `dataset_run.bounds`, the main geometries run's output
  geometries, or the main product run's output summary bounds.
- Scope: the active organization plus `global`; anonymous visitors see `global` only and only when
  anonymous access is enabled.
- UI: `/console/library` ("Data Library"; `/console/data-library` redirects there). Searchable,
  sortable table with a map-drawn bounds filter; rows link to detail pages with `?from=library`.
- It is a **read-only discovery index**. There is no upload, no workflow submission and no STAC
  catalogue. The "Data Management" pages (Datasets, Boundaries, Products) are the admin views of
  the same resources.

## 8. Provenance display (today) and workflow templates

Each run page (dataset, geometries, product) has the tabs Overview, Explore, Lineage, Usage.

| Field | Shown? | Where |
|---|---|---|
| `workflowDag` | Yes | Lineage tab, `apps/web/components/workflow-dag-chart.tsx`: step label, order, `completed_at`, `source.function`, `source.github` (external link), `command`, `inputs`, `outputs`. |
| `workflowDagSimple` | Yes | Lineage tab, `apps/web/components/simple-workflow-dag-chart.tsx`: inputs → methods → outputs (+ indicators). Inputs with `run_id` link to the run page. |
| `provenanceJson`, `provenanceUrl`, `imageCode`, `imageTag` | Effectively no | Only `apps/web/components/form/crud-form-run-fields.tsx` renders them, in edit mode, and the form is seeded with `name`/`description`/`bounds` only, so they appear empty. |
| Provenance file at `provenanceUrl` | No | The client never fetches it. |

Known issue: provenance fields are stored and returned by `GET /api/v0/*-run/:id` but not
displayed. Report "Sources" list products, datasets and geometries, not run-level provenance
(`apps/server/src/lib/report-sources.ts`).

Options for showing a workflow template next to a run, least to most invasive:

1. Put a link to the template in `workflowDag[].source.github` or `command`, or name it in
   `workflowDagSimple.methods`. Renders today with no app change.
2. Embed the template (or its URL and digest) in `provenanceJson` and add a read-only viewer to a
   fork's Lineage tab. Presentation-only change; no S3 or CORS dependency because the JSON is in
   Postgres.
3. Use the free-form run `metadata` (jsonb). Returned, not rendered; same viewer approach as 2.
4. Add a new column. This is a contract change (schemas, migration, server) and should be
   upstreamed.

Fetching `provenanceUrl` from the browser would need the same public-read and CORS setup as data
files. How the toolkit and Argo templates populate these fields:
[Publishing workflows with provenance](../30-processing/publishing-workflows-with-provenance.md).

## 9. Toolkit integration contract

`csdr-cloud-spatial/csdr/app_integration.py` reads `CSDR_API_HOSTNAME` (default
`http://localhost:4000`; the toolkit appends `/api/v0/...`) and `CSDR_API_KEY`. It sends
`x-api-key` and `Content-Type: application/json` and **no organization header**.

| Toolkit function | Endpoint | Body handling |
|---|---|---|
| `post_provenance(type="dataset")` | `POST /api/v0/dataset-run` | `id` → `datasetId`. No run id is sent, so **every call creates a new run** with a server UUID. |
| `post_provenance(type="geometry")` | `POST /api/v0/geometries-run` | `id` → `geometriesId`; `geometriesRunId` → `id`. |
| `post_provenance(type="product")` | `POST /api/v0/product-run` | `id` → `productId`; `productRunId` → `id`. |
| (all three) | | Drops `sourceUrl`, `sourceMetadataUrl`, `provenanceUpdated`; sets `provenanceJson` to the whole provenance dict. Unknown keys are stripped by Zod. |
| `post_geometry_output_bulk` | `POST /api/v0/geometry-output/bulk` | `{geometriesRunId, outputs:[{id?, name, geometry, properties?}]}` |
| `post_geometry_output` | `POST /api/v0/geometry-output` | Per-feature fallback |
| `post_product_output_bulk` | `POST /api/v0/product-output/bulk` | `{productRunId, indicatorId, timePoint, outputs:[{geometryOutputId, value, id?}]}` |

Server preconditions the toolkit must satisfy:

1. The parent `dataset`, `geometries` or `product` already exists **in the key owner's active
   organization**. The check compares `organizationId` with the active organization even for
   super admins.
2. The key owner is `org_admin` or `super_admin` there and, in production, has 2FA enabled.
3. Any `dataPmtilesUrl` resolves to HTTPS, is not a local or private host, and its origin is in
   `PMTILES_ALLOWED_ORIGINS` (`apps/server/src/lib/url-security.ts`). Otherwise 422.
4. A product run's `datasetRunId` and `geometriesRunId` belong to the product's declared dataset
   and geometries (`apps/server/src/routes/product-run.ts`).
5. For product outputs, the product run has a `geometriesRunId`, every `geometryOutputId` belongs
   to it, and the indicator is readable (`apps/server/src/routes/product-output.ts`).
6. Each JSON body is at most 25 MB. Geometry names are unique per run. Run ids are new (posting an
   existing id returns 500).

What the toolkit does **not** do (run these from the console or another client):

| Step | Endpoint | Effect if skipped |
|---|---|---|
| Make the run the latest version | `POST /api/v0/<dataset\|geometries\|product>-run/:id/set-as-main-run` | Run stays `draft`; no data-library bounds hits; product cannot become public. |
| Build the product output summary | `POST /api/v0/product-run/:id/refresh-summary` | **Not trigger-maintained** despite the comment in `db.ts`. Without it charts, the product listing and the public-visibility gate do not work. |
| Change visibility | `PATCH /api/v0/<type>/:id/visibility` | Resource stays `private`. |
| Create parent resources and indicators | `POST /api/v0/dataset`, `/geometries`, `/product`, `/indicator/measured` | Run registration fails precondition 1. |

## 10. Deployment

**Image.** The only published image is built from `docker/single-file.Dockerfile`
(node:22-bookworm-slim + Debian Chromium; Alpine Chromium breaks MapLibre WebGL in PDFs). It runs
web on :3000 and the API on :4000 under `docker/single-file-entrypoint.mjs`; if either process
exits the other is stopped and the container exits. Non-root (uid 1001), `NODE_ENV=production`.

| Path in image | Content |
|---|---|
| `/app/frontend/standalone/` | Next.js standalone web |
| `/app/backend/app/index.js` | API |
| `/app/backend/migrate/index.js` + `drizzle/` | Migration runner |
| `/app/backend/seed/index.js` + `drizzle/` | Seed script |
| `/app/single-file-entrypoint.mjs` | Supervisor |

**Registry.** `.github/workflows/build-docker.yaml` ("Publish Docker Image") runs on `v*.*.*`
tags or manual dispatch, checks package versions, assumes an AWS role by OIDC and pushes to
`<ecr-registry>/<repo>` with tags `vX.Y.Z` and `sha-<12 chars>` (manual runs: `manual-<n>`).
There is **no `latest`** tag; images are immutable and promoted by the operations repository
(`docs/release.md`). Separate `docker/server.Dockerfile` and `docker/web.Dockerfile` exist but are
not built in CI.

**Migrations are not run on startup.** Run before each rollout, from the migrate directory
(the folder path is relative):

```bash
cd /app/backend/migrate && node index.js
```

The migrate command loads the server env schema, so it needs the database variables **and**
`BETTER_AUTH_SECRET`. Migrations are forward-only and must stay compatible with the previous
release (`docs/database.md`). Snapshot the database first in production.

**Seed** (`cd /app/backend/seed && node index.js`, needs `INITIAL_USER_*`): creates organization
`csdr` (slug `sdf`), super admin `super-admin` (2FA off) and sample forest-cover data; skips if
organization `csdr` exists. Not for production (`docs/database.md`).

**Health.**

| Endpoint | Meaning |
|---|---|
| `GET /api/v0/healthcheck` | Liveness; does not check dependencies. Returns build info. |
| `GET /api/v0/readiness` | 200 `{status:"ready"}` or 503 when `SELECT 1` fails. |
| `GET /api/v0/version` | Build metadata plus `databaseMigrationCount`. |
| Web | No health route; use `GET /login` on :3000 if needed. |

**Kubernetes Deployment contract.** The repo ships no manifests or Helm chart. A complete
skeleton is [`examples/app/kubernetes-deployment.yaml`](../../examples/app/kubernetes-deployment.yaml).

| Concern | Requirement |
|---|---|
| Ports | One container, ports 3000 (web) and 4000 (api). |
| Routing | Same host. `/api` (prefix) → 4000 **without path rewrite**; `/` → 3000. `/api/auth/*` is served by the API too. |
| Probes | Liveness `GET :4000/api/v0/healthcheck`; readiness `GET :4000/api/v0/readiness`. |
| Secrets | `BETTER_AUTH_SECRET`, database password (or `DATABASE_URL`), SMTP credentials. |
| Report bucket | IRSA ServiceAccount with `s3:PutObject` and `s3:GetObject` on `<private-bucket>/reports/*`; set only `S3_BUCKET_NAME` and `AWS_REGION`. The bucket can stay private. |
| Migrations | A Job (or init container) running the migrate command before the new ReplicaSet rolls out. |
| Egress | Database; S3; SMTP; **its own `APP_URL`** (PDF renderer hairpin through the ingress); `api.protomaps.com`; every `PMTILES_ALLOWED_ORIGINS` origin. |
| Chromium | Enough memory (inferred: 1–2 GiB headroom) and a writable `/tmp`; Chromium runs with `--disable-dev-shm-usage --no-sandbox`, so `/dev/shm` size matters less. |
| Replicas | Rate limiters are in-memory per process; with N replicas the effective limits are N times larger and uncoordinated. |

## 11. Known issues (checked 2026-11, csdr-cloud-spatial-app@580f2c2)

1. Known issue: provenance fields (`provenanceJson`, `provenanceUrl`, `imageCode`, `imageTag`)
   are not shown in view mode and appear empty in edit mode (likely a regression from the run
   page redesign, commit `37e6be0`).
2. Known issue: the product output summary is not trigger-maintained (the `db.ts` comment is
   wrong; the only trigger, in migration `0041`, protects the org-admin floor). Only
   `refresh-summary` populates it.
3. Known issue: toolkit gaps. No `set-as-main-run`, `refresh-summary`, visibility or organization
   header; dataset runs always get new UUIDs (duplicates on re-runs); run `PATCH` cannot change
   `dataUrl` or `provenanceJson`, so corrections need delete and re-create, and a main run cannot
   be deleted; re-posting an existing run id returns 500 rather than 409.
4. Known issue: `PMTILES_ALLOWED_ORIGINS` defaults to empty (all PMTiles rejected), is missing
   from `.env.example.caddy` and `docker-compose.yml`, matches only exact origins, and blocks local
   SeaweedFS (HTTP/localhost).
5. Known issue: `s3://` resolution supports only the AWS global endpoint
   (`https://<bucket>.s3.amazonaws.com`) and is duplicated in three client files. Parquet and
   GeoParquet are downloaded whole into the browser (no row-group range reads).
   `apps/web/app/console/dataset/_components/dataset-explore-table.tsx` does not check `resp.ok`.
6. Known issue: the dataset map hard-codes the Protomaps style URL (with an embedded key) and
   ignores `MAP_STYLE_URL`.
7. Known issue: CORS `allowHeaders` omits `x-api-key` (affects only cross-origin browser clients
   using API keys).
8. Known issue: `docker-compose.yml` is stale: missing `BETTER_AUTH_SECRET`, `APP_URL`,
   `TRUSTED_ORIGINS` and S3/region settings; references an undeclared `DEFAULT_ORG_ID`; uses Alpine
   images that break PDF maps; points Chromium at `/usr/bin/chromium-browser`.
9. Known issue: docs drift from code. `docs/requirements/report-publishing.md` says any editor may
   publish (code: `org_admin`/`super_admin` only); `access-control.md` names the bootstrap org
   `default-organization` (code: `csdr`); `docs/requirements.md` mentions Vercel;
   `development-workflow.md` points at `src/lib/auth.ts` (now a directory); the "minimum env" in
   `docs/deployment.md` omits `AUTH_BASE_URL`, `AUTH_EMAIL_MODE` and SMTP; commit `11a1ff6`
   "Bump to 0.3.2" actually bumps to 0.3.3.
10. Known issue: production mode requires 2FA for every write by `org_admin`/`super_admin`,
    including API-key writes; the seeded super admin has 2FA off, and the bypass flag has no effect
    in the container image because `NODE_ENV=production` is baked in.
11. Known issue: anonymous public read is off by default in production.
12. Known issue: in-memory rate limiters do not coordinate across replicas; the IP limiter is
    skipped when no `x-forwarded-for`/`x-real-ip` header is present.
13. Known issue: unused env vars: `EMAIL_CATCHER`, `IS_DOCKER_COMPOSE`, `IS_SINGLE_FILE_DOCKER`, the
    web's `ACCESS_CONTROL_ALLOW_ANONYMOUS_PUBLIC`, `GOOGLE_*`.
14. Ten small TODOs in code (e.g. Better Auth 429s missing from OpenAPI, dataset-map asset/year
    selection, world-spanning bbox handling, chart-usage invalidation scope).
15. Stated limitations (`readme.md`, `docs/architecture.md`): no frontend tests; inconsistent
    frontend patterns.
16. Unimplemented requirements (`docs/requirements.md`): user-driven workflows (uploads, pipeline
    triggers, method catalogue), pipeline integration and PDF certificates. The app only receives
    results.
17. Known issue: list endpoints default to `createdAt desc` with no tie-breaker (`defaultOrderBy`
    in `apps/server/src/utils/query.ts`). Rows bulk-inserted with equal timestamps can repeat or
    vanish across pages: paging 328 boundary outputs at `size=50` without `sort` returned 287 unique
    ids on the reference deployment (checked 2026-11-24). Pass `sort=name` (or another unique
    column) when paging, and add a unique tie-breaker upstream.
18. Known issue: validation errors send `issues[].path` as a dot-joined string while the OpenAPI
    schema declares an array.

## Related

- [Architecture](../00-overview/architecture.md)
- [Data model](../00-overview/data-model.md)
- [Processing toolkit](processing-toolkit.md)
- [Connecting the app to data](../20-deployment/connecting-the-app-to-data.md)
- [Deployment tiers](../20-deployment/deployment-tiers.md)
- [Secrets and identity](../20-deployment/secrets-and-identity.md)
- [Customising the interface](../40-app-customisation/customising-the-interface.md)
- [API and data contract](../40-app-customisation/api-and-data-contract.md)
- [Building on the API](../50-downstream/building-on-the-api.md)
- [Example app manifests](../../examples/app/README.md)
