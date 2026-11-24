# Worked example: the Global Ocean Accounts Dashboard

**Purpose:** Describe, as a pattern to copy and to learn from, how a real public application consumes
the reference SDF deployment: its architecture, every upstream call, how SDF resources become
domain concepts, how it handles versions and provenance, and where it is fragile.

**Read this when:** you are designing a downstream application and want a concrete, working
reference for the guidance in [Building on the API](building-on-the-api.md).

Facts below were checked on 2026-11-24 against `goap-oceaneez-accounts@562317a`
(public: `SustainableDevelopmentReform/goap-oceaneez-accounts`) and the reference deployment
`https://data.dev.sd17.org` (API 0.3.3). Paths are relative to that repository unless prefixed
`csdr-cloud-spatial-app/`.

## 1. What it is

The Global Ocean Accounts Dashboard (`https://accounts.spatialdataframework.org`) is a live,
provenance-first starting point for national ocean ecosystem accounts in the style of SEEA
Ecosystem Accounting. A user picks a marine accounting area (an exclusive economic zone), and the
dashboard builds an account: measured **extent** of seagrass, mangrove and coral reef from the SDF,
then condition, physical services, optional monetary values and asset value from editable default
factors. It describes itself as indicative and educational, not official statistics (`README.md`).

| Aspect | Choice | Where |
|---|---|---|
| Framework | Next.js App Router with server-side rendering and route handlers, React, strict TypeScript | `package.json`, `next.config.ts` |
| Why Next.js | Server route handlers host the data façade (ADR 0001) | `docs/decisions/0001-nextjs-over-vite.md` |
| Validation | zod schemas at every boundary (upstream responses and façade responses) | `src/sdf/schema.ts` |
| Hosting | AWS Amplify Hosting, `WEB_COMPUTE` platform, Next.js SSR, Amplify-managed CloudFront cache (`AMPLIFY_MANAGED_NO_COOKIES`), custom domain | `infra/terraform/amplify.tf` |
| Saved accounts | DynamoDB (on-demand billing, item TTL) behind the app's own `/api/state` routes | `infra/terraform/dynamodb.tf`, `src/lib/dynamo.ts`, `src/app/api/state/` |
| Infrastructure as code | Terraform | `infra/terraform/` |
| Build | Amplify builds `main`: typecheck, lint, unit tests, boundary and secret checks, then `next build` | `amplify.yml` |
| Data policy | Live only. No committed snapshots, vendored CSVs or data-sync commits; the SDF API is the single source of truth | `docs/decisions/0004-live-data-facade.md`, `docs/data-sources.md` |
| Access | Anonymous. The three products it reads are `global` on the reference deployment | `README.md`, `docs/data-sources.md` |

## 2. Architecture: a narrow server-side façade

```mermaid
flowchart LR
    subgraph Browser
        UI[React UI<br/>TanStack Query, staleTime 5 min]
    end
    subgraph Amplify["AWS Amplify (Next.js SSR)"]
        CDN[Managed CloudFront<br/>caches by s-maxage]
        IDX["/api/data/index"]
        AREA["/api/data/area/:areaId?runFingerprint="]
        UP[upstream.ts<br/>retry, coalescing, zod]
        ST["/api/state"]
    end
    DDB[(DynamoDB<br/>saved accounts)]
    SDF["SDF API<br/>data.dev.sd17.org/api/v0"]
    CON["SDF console pages<br/>/console/…"]

    UI -->|same origin only| CDN
    CDN --> IDX
    CDN --> AREA
    IDX --> UP
    AREA --> UP
    UP -->|anonymous GET| SDF
    UI -->|save / load| ST
    ST --> DDB
    UI -.->|provenance links| CON
```

Why a façade (from `docs/decisions/0004-live-data-facade.md` and the SDF code):

1. The dashboard origin is not in the SDF deployment's `TRUSTED_ORIGINS`, and `x-api-key` is not an
   allowed CORS header (`csdr-cloud-spatial-app/apps/server/src/app.ts`).
2. The SDF applies a 50 requests/s per-IP limit. A CDN in front of two low-cardinality endpoints keeps
   upstream load proportional to cache misses, not users.
3. The browser's Content Security Policy allows `connect-src 'self' data:` only (`next.config.ts`), so
   the browser cannot reach the SDF host at all. The upstream modules (`src/sdf/config.ts`,
   `src/lib/upstream.ts`, `src/lib/catalogue.ts`) import `server-only`.
4. The façade can validate, join and reshape three products into one domain-specific response.
5. Only one file may contain the upstream host literal (`src/sdf/config.ts`, enforced by
   `scripts/check-boundaries.mjs`); everything else reads `SDF_BASE_URL`.

## 3. Upstream call sequence

All calls are anonymous `GET`s relative to `SDF_BASE_URL`, made by `src/lib/catalogue.ts` through
`fetchSdf` in `src/lib/upstream.ts`.

| # | Upstream path | Query | Returns / used for |
|---|---|---|---|
| 1 | `/api/v0/product/{productId}` (×3: seagrass, mangrove, coral) | none | `mainRunId`; `mainRun.{imageTag, imageCode, provenanceJson{dataUrl, geometriesRunId, workflowDag}, geometriesRun{id, geometries}, outputSummary.timePoints}`; `geometries` |
| 2 | `/api/v0/geometries-run/{geometriesRunId}/outputs` | `size=400` | All 328 EEZ boundaries, attributes only |
| 3 | `/api/v0/product-run/{mainRunId}/outputs/export` (×3) | none | Full value table per product (up to about 1 MB) for the area index, availability and global totals |
| 4 | `/api/v0/geometry-output/{geometryOutputId}` | none | One area's GeoJSON geometry and its `geometriesRun` |
| 5 | `/api/v0/product-run/{mainRunId}/outputs/export` (×3) | `geometryOutputId={areaId}` | One area's time series per product (about 3 kB each) |

```mermaid
sequenceDiagram
    participant B as Browser
    participant F as Façade (Next.js)
    participant S as SDF API
    B->>F: GET /api/data/index
    par three products
        F->>S: (1) GET /product/{id}
    end
    F->>F: check all three share one geometries run
    F->>S: (2) GET /geometries-run/{id}/outputs?size=400
    par three products
        F->>S: (3) GET /product-run/{mainRunId}/outputs/export
    end
    F-->>B: index {runFingerprint, products, areas} (s-maxage 900)
    B->>F: GET /api/data/area/{areaId}?runFingerprint=…
    par three products
        F->>S: (1) GET /product/{id}
    end
    F->>S: (2) GET /geometries-run/{id}/outputs?size=400
    alt fingerprint differs
        F->>S: (3) ×3 rebuild index
        F-->>B: 409 stale-fingerprint + currentIndex
    else fingerprint matches
        par
            F->>S: (4) GET /geometry-output/{areaId}
            F->>S: (5) ×3 GET /product-run/{mainRunId}/outputs/export?geometryOutputId=
        end
        F-->>B: area response (s-maxage 300)
    end
```

Upstream calls per CDN miss: 7 for the index, 8 for an area, 11 for a stale area request.

Endpoints it does **not** use: `/indicator` (indicator ids are hard-coded in `src/sdf/products.ts`),
dataset endpoints, paginated product outputs, vector tiles, and files in the data bucket.

Off the runtime path, `scripts/generate-reference-data.mjs` builds static reference files under
`reference/` from the same endpoints plus the Marine Regions WFS, `scripts/verify-sdf.mjs` is a live
regression monitor, and `scripts/record-fixtures.mjs` records responses for hermetic tests only
(`scripts/check-boundaries.mjs` forbids `src/` from importing fixtures).

## 4. Mapping SDF resources to accounting concepts

| SDF resource | Dashboard concept | Where |
|---|---|---|
| `product` (three fixed ids) | Ecosystem source: seagrass, mangrove, coral reef ("geomorphic reef extent") | `src/sdf/products.ts` |
| indicator `sum-seagrass-area`, `sum-mangrove-area`, `sum-reef-area` (m²) | Extent measure; converted to km² for display and hectares for the accounting engine | `src/sdf/products.ts`, `src/sdf/normalise.ts` |
| `product.mainRunId` / `mainRun` | The current, authoritative version of each extent series | `src/lib/catalogue.ts` |
| `mainRun.geometriesRun` (Global Exclusive Economic Zones) | The set of accounting areas; all three products must share it | `src/lib/catalogue.ts` (`geometrySource`) |
| `geometryOutput.id` | **Accounting-area identity**: the `/account/:areaId` URL and the saved account's `areaId`. ISO codes do not define identity; overlapping claims and joint regimes are separate areas; landlocked polygons are excluded | `docs/decisions/0003-accounting-area-and-periods.md` |
| geometry `properties` (`UNION`, `POL_TYPE`, `ISO_TER1`, `ISO_SOV1`, `AREA_KM2`, `MRGID_EEZ`, `x_1`, `Y_1`) | Area name, type, ISO code, area (EEZ plus land), join key to Marine Regions, centroid | `src/lib/catalogue.ts` |
| product output rows (`timePoint`, `value`) | Extent time series; each `timePoint` mapped to an explicit accounting period (e.g. a seagrass composite period, otherwise the calendar year) | `src/sdf/products.ts`, `src/lib/catalogue.ts` |
| value > 0, value = 0, or area outside the product's mapped domain | Availability: `measured`, `zero`, `not-mapped` | `src/lib/catalogue.ts`, `docs/data-sources.md` |
| `mainRun.provenanceJson`, `imageTag`, `imageCode` | Per-ecosystem provenance block: `dataUrl`, `workflowDag`, container image, source code commit | `src/lib/catalogue.ts` |

The accounting engine (`src/engine/extent.ts`) builds opening, closing and net-change extent per
ecosystem and tags measured nodes `source: 'SDF product output'`. It never sums series with unlike
periods.

## 5. Versions: the run fingerprint

The dashboard never pins a run at runtime. It always follows `product.mainRunId`, so a new main run
upstream changes the dashboard automatically.

1. **Fingerprint.** `runFingerprint = sha256(sorted("productId:mainRunId") joined by "|")` truncated to
   24 hex characters (`src/lib/catalogue.ts`). The index response carries it.
2. **Client contract.** The browser must send exactly one well-formed `runFingerprint` with every area
   request. It is also part of the TanStack Query key (`src/sdf/query-keys.ts`). The index endpoint
   rejects any query string. This keeps CDN keys canonical and makes cached area responses
   coherent with the index they came from.
3. **Stale handling.** If the fingerprint the client sent differs from the current one, the area route
   returns **409** `stale-fingerprint` with a freshly built `currentIndex`
   (`src/app/api/data/area/[areaId]/route.ts`). Errors are `no-store`.

## 6. Caching and retries

| Layer | Setting | Where |
|---|---|---|
| CDN, index | `public, s-maxage=900, max-age=0, must-revalidate` (`SDF_CACHE_TTL_COUNTRY_INDEX`) | `src/app/api/data/index/route.ts`, `src/sdf/config.ts` |
| CDN, area | `public, s-maxage=300, max-age=0, must-revalidate` (`SDF_CACHE_TTL_OUTPUTS`) | `src/app/api/data/area/[areaId]/route.ts` |
| CDN, errors | `no-store` | both routes |
| Server process | Coalesces concurrent identical upstream requests; upstream fetch is `cache: 'no-store'` | `src/lib/upstream.ts` |
| Retry | 3 attempts in a 10 s budget; exponential backoff with jitter; honours `Retry-After`; retries 408, 429, 5xx and network errors only | `src/lib/upstream.ts` |
| Browser | TanStack Query `staleTime` 5 minutes | `src/sdf/hooks.ts` |

`SDF_CACHE_TTL_PRODUCT`, `SDF_CACHE_TTL_GEOMETRIES` and `SDF_CACHE_TTL_INDICATORS` are defined in
`src/sdf/config.ts` but no route reads them: product and boundary lists are fetched again on every
façade cache miss.

## 7. Provenance and the reproduction capsule

Every ecosystem in an area response carries `productId`, `productRunId`, `indicatorId`, the
series, `provenance{imageTag, imageCode, dataUrl, workflowDag}` and a `consolePath`. The response
also carries `consoleBaseUrl` (the SDF host) and `sourceRetrievedAt`. The UI links:

- "Inspect product" → `/console/product/{productId}` (`src/components/account-context.tsx`)
- "Inspect geometry run" → `/console/geometries/run/{geometriesRunId}` (`src/components/locator.tsx`)

When a user saves an account (DynamoDB) or exports a PDF, the dashboard writes a **reproduction
capsule** (`src/lib/snapshot.ts`, `schemaVersion: 2`):

| Field | Content |
|---|---|
| `appVersion`, `engineVersion`, `factorLibraryVersion` | Versions of the dashboard's own code and defaults |
| `areaId` | The `geometryOutput.id` |
| `witness.savedAt`, `witness.retrievedAt` | When saved; when the SDF data was retrieved |
| `witness.ecosystems.<seagrass\|mangrove\|coral>` | `productId`, `productRunId`, `periods`, `valuesHa`, `imageTag`, `imageCode`, `workflowDag`, `dataUrl`, absolute `consoleUrl` |
| `resolvedBaseline`, `baselineOverrides`, `usedFactors`, `scenarios` | Every input the account used |
| `snapshot` | Compact trace of computed results |
| `canonicalDigest` | `fnv1a64:` digest of the canonicalised capsule |

On reload, `compareSavedBasis` (`src/lib/saved-basis.ts`) compares the saved `productRunId`s,
engine version and factor library version with the current ones and reports, for example, "Mangrove
product run moved from X to Y". The user is offered an explicit fork instead of a silent
recomputation (`src/components/saved-account-view.tsx`).

## 8. Consistency checks it performs

From `src/lib/catalogue.ts` (`geometrySource`, `accountingAreaGeometry`):

1. For each product, `provenanceJson.geometriesRunId` equals `mainRun.geometriesRun.id`.
2. For each product, `product.geometries.id` equals `mainRun.geometriesRun.geometries.id`.
3. All three products share one geometries product and one geometries run; otherwise the build throws.
4. A fetched geometry output belongs to that geometries run and geometries product.
5. The fetched output's `csdr-name` matches the name in the boundary list.
6. Every upstream response is parsed with a zod schema (`.passthrough()` for upstream, strict for its own).

## 9. What it deliberately does not do

- **No snapshots.** No build-time copy of SDF data, no vendored CSVs, no data-sync commits.
- **No fallback.** If the SDF is unreachable after retries, the façade returns 502
  `live-data-unavailable` ("No cached or fabricated figures have been substituted") and the UI says
  live data is unavailable. Only the CDN copy, while within its TTL, keeps serving.
- **No API key.** The runtime path is anonymous. The façade supports an optional server-side key and
  organisation header for non-public deployments, but production does not use one.
- **No browser-to-SDF traffic.**
- **No bucket reads.** `dataUrl` is shown as provenance, never fetched.

## 10. Fragilities to learn from

Each item is a design choice that works today and will break under a specific upstream change. Each
maps to a rule in [Building on the API](building-on-the-api.md).

| # | Fragility | What breaks it | Do instead |
|---|---|---|---|
| 1 | **Hard-coded product and indicator ids** (`src/sdf/products.ts`); scripts also hard-code run, geometries-run and area ids | A new product version, e.g. the reference deployment now also has a `Global Mangrove Watch v4` product while the dashboard reads v3; any product re-created with a new id | Discover products by dataset, geometries and indicator at startup, or monitor for new candidates and alert |
| 2 | **Reference data not checked against main runs.** `reference/country-domains.json` records a geometries run id, per-product run ids and mapped area ids, but the runtime never compares them with the live `mainRunId` | A new main run with different coverage misclassifies `zero` vs `not-mapped`; a new geometries run changes area ids and breaks domain lists, review flags, bookmarked `/account/:id` URLs and saved capsules | Compare stored run ids with live ones on every build and fail, warn or regenerate |
| 3 | **`size=400` truncation.** The boundary list is one request with `size=400` and no check of `totalCount` | A geometries run with more than 400 boundaries is silently cut off. Adding pagination without `sort` would also hit the unstable default order | Loop on `pageCount` with `sort=name`, de-duplicate, assert `totalCount` |
| 4 | **Single geometries run assumption.** The index build throws if the three products' main runs reference different geometries runs | Re-running one product against a new EEZ version takes the whole dashboard to 502 | Detect it, keep serving the last consistent set with a banner, and alert |
| 5 | **Shared rate limit.** All users share the hosting platform's egress IPs and therefore the SDF's 50 requests/s per-IP budget; each miss costs 7–11 calls and the index pulls three full exports | A traffic spike or a cold CDN after deployment produces 429s | Cache product, boundary and run-keyed responses separately with long TTLs; use filtered exports; limit concurrency |
| 6 | **Visibility dependency.** Anonymous reads need all three products and the EEZ geometries to stay non-private. One product was once found `private` and returned 404 until it was changed | Any visibility change upstream takes the dashboard down | Scheduled monitor (`scripts/verify-sdf.mjs` exists but is run manually); alert on 404 |
| 7 | **Development host.** The base URL is the reference development host. Moving to a production host is one variable, but console URLs saved in capsules are absolute and keep the old host, and product ids must match on the new host | Host migration or tear-down of the development deployment | Store host-relative console paths plus a host id; map ids explicitly when migrating |
| 8 | **409 handled as an error.** The client throws on 409 instead of adopting `currentIndex` (`src/sdf/client.ts`) | Users see "Live data is unavailable" for up to five minutes after a main run moves | Adopt `currentIndex` and retry the area once |
| 9 | **Mutable console link.** "Inspect product" links the product page, whose main run changes | A citation followed later shows a different run | Link `/console/product/run/{productRunId}` as well |
| 10 | **Client-side indicator filtering.** Exports are fetched unfiltered and filtered by indicator in the façade | Products that gain more indicators return larger exports | Pass `indicatorId` to the export endpoint |

## 11. What to copy

1. A narrow façade with canonical, low-cardinality URLs and `s-maxage` caching.
2. A run fingerprint that ties every cached response to the set of main runs it came from.
3. Strict validation of upstream responses and explicit consistency checks before joining products.
4. A reproduction capsule that stores run ids, image tag, code commit, workflow DAG and data URL
   with every saved result, and a diff against the current runs on reload.
5. Provenance links from every figure back to the SDF console, and plain statements of upstream data
   caveats (`docs/data-sources.md` documents reef-extent and area definitions rather than hiding them).

## Related

- [Building on the API](building-on-the-api.md)
- [Downstream applications overview](README.md)
- [Example clients and OpenAPI snapshot](../../examples/downstream/README.md)
- [API and data contract](../40-app-customisation/api-and-data-contract.md)
- [Web app component](../10-components/web-app.md)
