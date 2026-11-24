# Connecting an app instance to processed data

**Purpose:** Make data processed on a laptop, a VM or the cluster load in a given app instance:
the URL rules, the bucket policy and CORS, `PMTILES_ALLOWED_ORIGINS`, API registration, and how
to verify each piece.

**Read this when:** a run is registered but its map or table does not load; you stand up a new app
instance (dev, prod, a project instance) against existing data; or you process data somewhere new
and want it visible in an app.

Checked 2026-11 against `csdr-cloud-spatial-app@580f2c2` (v0.3.3) and `csdr-cloud-spatial` at the
same date. App paths are relative to `csdr-cloud-spatial-app`. Component reference:
[Web app](../10-components/web-app.md).

---

## 1. The principle

The API stores **URLs**, not data. The browser fetches data files **directly** from object storage
over HTTPS. The server never proxies run data.

```mermaid
sequenceDiagram
  participant T as Toolkit (laptop / VM / cluster)
  participant S as Object storage (data bucket)
  participant A as App API
  participant B as Browser on https://app-host
  T->>S: write data + PMTiles + .provenance.json
  T->>A: POST /api/v0/*-run {dataUrl, dataPmtilesUrl, provenanceUrl, ...}
  B->>A: GET /api/v0/dataset-run/{id}
  A-->>B: {dataUrl: "s3://bucket/key", ...}
  Note over B: s3://bucket/key -> https://bucket.s3.amazonaws.com/key
  B->>S: GET (Origin: https://app-host, Range: bytes=...)
  S-->>B: 200/206 + Access-Control-Allow-Origin
```

So three independent things must be right for a run to display:

1. The stored URL resolves to a **public HTTPS** location the browser can reach.
2. That location answers **anonymous** `GET`/`HEAD` and sends **CORS** headers for the app's
   origin.
3. For PMTiles, the URL's origin is listed in the instance's `PMTILES_ALLOWED_ORIGINS`
   (checked when the run is created).

Product charts, tables and KPIs, and boundary (geometries) maps, come from PostGIS through the API
and need none of the above.

## 2. Which fields hold URLs

| Field | On | Read by the browser? | Notes |
|---|---|---|---|
| `dataUrl` | all runs | Yes, for `geoparquet` and `stac-geoparquet` dataset runs | Whole-file fetch. Stored only for other types. |
| `dataPmtilesUrl` | dataset and geometries runs | Yes | Validated on create against `PMTILES_ALLOWED_ORIGINS` (`apps/server/src/lib/url-security.ts`). |
| `provenanceUrl` | all runs | **No** | Stored string only; the UI never fetches it. |
| COG `href`s inside a STAC-GeoParquet file | dataset runs (`stac-geoparquet`) | Yes | Read with HTTP range requests. Also rewritten if `s3://`. |
| `sourceUrl`, `sourceMetadataUrl` | dataset, geometries | Rendered as links | On the parent resource, not the run. |

### `s3://` rewriting

Three client helpers rewrite `s3://<bucket>/<key>` to `https://<bucket>.s3.amazonaws.com/<key>`
and pass every other string through unchanged
(`apps/web/app/console/dataset/_components/dataset-run-map.tsx`,
`apps/web/app/console/dataset/_components/dataset-explore-table.tsx`,
`apps/web/app/console/geometries/_components/choropleth-map-viewer.tsx`). The server-side PMTiles
validator uses the same rule. Consequences:

| Storage | What to store on the run | `PMTILES_ALLOWED_ORIGINS` entry |
|---|---|---|
| AWS S3, bucket reachable on the global endpoint | `s3://<data-bucket>/<key>` (what the toolkit writes) | `https://<data-bucket>.s3.amazonaws.com` |
| AWS S3, bucket in an opt-in region (launched after March 2019) | Full regional URL `https://<data-bucket>.s3.<region>.amazonaws.com/<key>` | `https://<data-bucket>.s3.<region>.amazonaws.com` |
| CloudFront or another CDN | Full `https://<cdn-host>/<key>` | `https://<cdn-host>` |
| Other S3-compatible store (R2, GCS, Azure via gateway, MinIO with TLS) | Full `https://...` URL | That exact origin |
| Local disk path | Stored as-is; **never renders** | n/a (rejected) |
| `http://` or `localhost` / private IP | Stored for `dataUrl`, but an HTTPS app page cannot fetch it (mixed content) and other users cannot reach your localhost; **rejected** for `dataPmtilesUrl` | n/a |

The opt-in-region row follows AWS's documented behaviour for the legacy global endpoint; it was
not re-tested here. New buckets outside `us-east-1` can also return temporary 307 redirects on the
global endpoint until DNS propagates (AWS documentation). The public reference bucket answers on
the global endpoint (verified 2026-11-24).

Known issue: the toolkit lowercases store URLs before opening them
(`csdr-cloud-spatial/csdr/io.py`, `get_store_with_prefix_from_url`). Keep bucket keys lowercase.

## 3. What renders, per data type

| Run | `dataType` | Browser fetches | Mechanism | Source |
|---|---|---|---|---|
| Dataset | `geoparquet` **with** `dataPmtilesUrl` | PMTiles header + tiles | Range requests; MapLibre `pmtiles://` source | `dataset-run-map.tsx`, `apps/web/app/console/dataset/run/[datasetRunId]/client.tsx` |
| Dataset | `geoparquet` without `dataPmtilesUrl` | No map. Explore table only. | | `client.tsx` (`mapShouldRender`) |
| Dataset | `geoparquet`, `stac-geoparquet` (Explore table) | `dataUrl`, whole file | `fetch` + parquet-wasm, paged client-side | `dataset-explore-table.tsx` |
| Dataset | `stac-geoparquet` (map) | `dataUrl` whole file, then each COG `href` | parquet-wasm reads `assets.*.href`, `bbox`, `datetime`; deck.gl COG layer uses range requests | `dataset-run-map.tsx` |
| Dataset | `parquet`, `zarr` | Nothing | URLs stored only | |
| Product | `parquet` | Nothing from `dataUrl` | Charts, tables, KPIs from `product_output` rows via API | |
| Geometries / product map | any | MVT tiles from the API | PostGIS `GET /api/v0/geometries-run/{id}/outputs/mvt/{z}/{x}/{y}`; the geometries run's `dataPmtilesUrl` is read for its header (bounds) only | `choropleth-map-viewer.tsx` |

Whole-file fetches mean large Parquet files will be slow or fail in the browser. Keep
browser-facing GeoParquet small, or provide PMTiles for maps.

When a geometries run has no `dataPmtilesUrl`, the choropleth takes its bounds from the chart's
`mapBbox` or the product run's output summary instead (inferred from
`choropleth-map-viewer.tsx`).

## 4. Bucket requirements

| Requirement | Why |
|---|---|
| Anonymous `s3:GetObject` on the data prefixes (covers `HeadObject`) | Plain `fetch` with no credentials; no presigning. |
| CORS: `AllowedOrigins` = every app origin that shows the data | Cross-origin `fetch` and range requests. |
| CORS: methods `GET`, `HEAD` | Reads only. |
| CORS: `AllowedHeaders` include `Range` (plus `If-Match`, `If-None-Match`) | `Range` triggers a preflight; the conditional headers are recommended for PMTiles clients. |
| CORS: `ExposeHeaders` `ETag`, `Content-Range`, `Content-Length`, `Accept-Ranges` | PMTiles reads `ETag` to detect changed files; range readers may read the others. |
| Server-side encryption SSE-S3 (not SSE-KMS) on public objects | Anonymous requests cannot use a KMS key (AWS behaviour). |
| S3 Block Public Access: `BlockPublicPolicy` and `RestrictPublicBuckets` off for this bucket (and not blocked at account level) | Otherwise the public-read policy is refused or ignored. |
| Keep private inputs in `<private-bucket>` or a non-public prefix | Public read is per prefix. |

Observed on the public reference bucket (2026-11-24): anonymous range `GET` returns 206 with
`Access-Control-Allow-Origin: https://data.dev.sd17.org`, `Access-Control-Allow-Headers: range`
and `Access-Control-Expose-Headers: etag`; a preflight from an unlisted origin returns 403. The
reference exposes only `ETag`; exposing the other headers is a safe superset.

### Ready-to-paste S3 CORS configuration

Also at [`examples/app/s3-cors.json`](../../examples/app/s3-cors.json). List every app origin
(scheme + host, no trailing slash, no path). `http://localhost:3000` is for local development;
remove it if you do not need it.

```json
{
  "CORSRules": [
    {
      "AllowedOrigins": [
        "https://<app-host>",
        "http://localhost:3000"
      ],
      "AllowedMethods": ["GET", "HEAD"],
      "AllowedHeaders": ["Range", "If-Match", "If-None-Match"],
      "ExposeHeaders": ["ETag", "Content-Range", "Content-Length", "Accept-Ranges"],
      "MaxAgeSeconds": 3000
    }
  ]
}
```

```bash
aws s3api put-bucket-cors --bucket <data-bucket> --cors-configuration file://examples/app/s3-cors.json
aws s3api get-bucket-cors --bucket <data-bucket>
```

`put-bucket-cors` **replaces** the whole configuration. Read the current one first and merge
origins; another app instance may depend on it.

### Ready-to-paste public-read bucket policy (one prefix)

Also at [`examples/app/s3-public-read-policy.json`](../../examples/app/s3-public-read-policy.json).
Replace `<public-prefix>` with the prefix the toolkit writes to (e.g. `datasets`). Add one
`Resource` line per public prefix.

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "PublicReadProcessedData",
      "Effect": "Allow",
      "Principal": "*",
      "Action": "s3:GetObject",
      "Resource": [
        "arn:aws:s3:::<data-bucket>/<public-prefix>/*"
      ]
    }
  ]
}
```

```bash
aws s3api put-public-access-block --bucket <data-bucket> \
  --public-access-block-configuration BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=false,RestrictPublicBuckets=false
aws s3api put-bucket-policy --bucket <data-bucket> --policy file://examples/app/s3-public-read-policy.json
```

`put-bucket-policy` also replaces the whole policy; merge with existing statements. In the
Terraform-managed environment make these changes in the infrastructure repository, not by hand:
[Infrastructure (Terraform)](../10-components/infrastructure-terraform.md).

## 5. `PMTILES_ALLOWED_ORIGINS`

| Rule | Detail (`apps/server/src/lib/url-security.ts`) |
|---|---|
| Format | Comma-separated list of origins, whitespace trimmed: `https://<data-bucket>.s3.amazonaws.com,https://<cdn-host>` |
| Exact match | The resolved URL's `origin` must equal an entry. No wildcards, no paths, no trailing slash. A regional S3 host does not match a global-endpoint entry. |
| Resolution | `s3://b/k` → `https://b.s3.amazonaws.com/k` before matching. |
| HTTPS only | `http://` URLs are rejected. |
| No local/private hosts | `localhost`, loopback, private and link-local addresses are rejected. Local SeaweedFS therefore **cannot** serve PMTiles. |
| Default | Empty, so **every** `dataPmtilesUrl` is rejected. |
| Failure | `422 Invalid PMTiles URL` with description "PMTiles URL origin is not allowed." (or the HTTPS / private-host variant). The whole run create fails, so the toolkit's registration step fails. |
| When checked | On `POST` of dataset and geometries runs. Changing the variable later does not affect existing runs. |
| Also | Each entry is added to the PDF renderer's allow-list. If a report map's geometries run has a PMTiles URL from a non-listed origin, preview and publish fail (`apps/server/src/lib/report-pdf-pmtiles.ts`). |

## 6. API registration (all scenarios)

| Setting | Rule |
|---|---|
| `CSDR_API_HOSTNAME` | Origin that serves `/api/v0` for the target instance, no trailing path (the toolkit appends `/api/v0/...`, `csdr-cloud-spatial/csdr/app_integration.py`). |
| `CSDR_API_KEY` | Key created at `/console/me/api-keys` by a user who is `org_admin` (or `super_admin`) in the organization that owns the parent dataset/geometries/product. |
| 2FA | In production mode the key owner must have 2FA enabled, or writes return 403. |
| `NODE_ENV` | The container image sets `NODE_ENV=production`. That disables `ACCESS_CONTROL_ALLOW_INSECURE_DEV_MFA_BYPASS` even on an instance you call "dev". Only `pnpm dev` (`NODE_ENV=development`) honours the bypass. |
| Organization | The toolkit sends no organization header; the key owner's persisted active organization, else first membership, is used. Give the toolkit's user exactly one membership, or create the parents in that organization. |
| Parents | Create the dataset, geometries, product and indicators first (console or `POST /api/v0/dataset` etc.). |
| After registration | The toolkit does not call `set-as-main-run`, `refresh-summary` or visibility endpoints. Do these in the console or with a client. See [Web app §9](../10-components/web-app.md#9-toolkit-integration-contract). |

Where `CSDR_API_HOSTNAME` points:

| Toolkit runs on | App runs on | `CSDR_API_HOSTNAME` |
|---|---|---|
| Laptop (host shell) | Laptop, `pnpm dev` or container with ports published | `http://localhost:4000` (the default) |
| Laptop (inside a Docker container) | Laptop | `http://host.docker.internal:4000` (on Linux add `--add-host=host.docker.internal:host-gateway`) |
| Laptop or VM | VM behind Caddy | `https://<app-host>` |
| Cluster (Argo pod) | Same cluster | `http://<app-service>.<app-namespace>.svc.cluster.local:4000` or `https://<app-host>` |
| Cluster | Another instance (e.g. a project instance) | `https://<app-host>` of that instance |

Calling the in-cluster Service directly avoids the ingress hairpin and the per-IP rate limiter
(no `x-forwarded-for`). The 10,000 requests/hour per key limit still applies.

---

## 7. Scenario 1: laptop processing + local app

Local disk outputs **cannot** be rendered by the browser. The toolkit stores local paths as given
(`csdr-cloud-spatial/csdr/io.py`, `get_url_from_store` returns the local prefix for a
`LocalStore`), and a web page cannot read files from your disk. Choose one option explicitly.

### Option A: write outputs to a real bucket (full rendering)

1. Create or choose `<data-bucket>` and a public prefix. Apply §4 with `http://localhost:3000`
   in `AllowedOrigins`.
2. In the app's `.env` (from `.env.example.local`) set
   `PMTILES_ALLOWED_ORIGINS=https://<data-bucket>.s3.amazonaws.com`. Restart the API.
3. Start the app with `pnpm dev` so `NODE_ENV=development` and
   `ACCESS_CONTROL_ALLOW_INSECURE_DEV_MFA_BYPASS=true` take effect. Procedure:
   [Local development](local-development.md).
4. Create the parent resources in the console and an API key at `/console/me/api-keys`.
5. Give the laptop AWS credentials that can write to the prefix (`AWS_PROFILE=...`; the toolkit
   uses the boto3 default chain).
6. Run the toolkit with its target location set to `s3://<data-bucket>/<public-prefix>/...` and
   with `CSDR_API_HOSTNAME=http://localhost:4000` and `CSDR_API_KEY=<api-key>`, posting to the
   database. See [Running a workflow](../30-processing/running-a-workflow.md).
7. If outputs were already written locally: upload them (`aws s3 cp` / `aws s3 sync`) and then
   re-run only the provenance step against the S3 URLs, e.g.
   `csdr provenance dataset --id <dataset-id> --dataset-url s3://<data-bucket>/<key> --dataset-type geoparquet --pmtiles-url s3://<data-bucket>/<key>.pmtiles --source-metadata-url <url> --post-to-database`.
   Run it in the same working directory as the processing so the local workflow step files are
   found, or pass `--workflow-dag` (inferred from `csdr-cloud-spatial/csdr/cli_provenance.py`).
   Runs already registered with local paths cannot be corrected (`PATCH` cannot change
   `dataUrl`); delete them.
8. Verify with §10.

### Option B: API-only (no file rendering)

Register runs with local paths and accept that dataset maps and Explore tables will not load.
What still works, because it comes from PostGIS: geometry outputs, boundary maps (MVT), product
outputs, charts, tables, KPIs, dashboards and reports (after `refresh-summary`). Do **not** send a
`dataPmtilesUrl`; any local or HTTP PMTiles URL makes the run create fail with 422.

Local SeaweedFS (`http://localhost:8333` in `docker-compose-dev.yml`) is for report PDFs. It does
not help with data display: PMTiles URLs on HTTP/localhost are rejected, and there is no
`s3://` → SeaweedFS rewrite in the client.

## 8. Scenario 2: VM processing + VM app

1. Deploy the app on the VM with HTTPS at `https://<app-host>`: [Single VM](single-vm.md) and
   [`examples/app/`](../../examples/app/README.md).
2. Use a real S3 bucket `<data-bucket>` with a public prefix (§4). Put `https://<app-host>` in
   `AllowedOrigins`.
3. Attach an **IAM instance role** to the VM with `s3:PutObject`/`s3:GetObject`/`s3:ListBucket`
   on the data prefixes (for the toolkit) and `s3:PutObject`/`s3:GetObject` on
   `<private-bucket>/reports/*` (for report PDFs). Do not put static keys in the env file. Details:
   [Secrets and identity](secrets-and-identity.md).
4. In the app env set `PMTILES_ALLOWED_ORIGINS=https://<data-bucket>.s3.amazonaws.com`,
   `S3_BUCKET_NAME=<private-bucket>`, `AWS_REGION=<region>`. Restart.
5. Enable 2FA for the user that owns the toolkit's key (the image runs in production mode).
6. Run the toolkit on the VM (container or host) with
   `CSDR_API_HOSTNAME=https://<app-host>` and the S3 target location.
7. Verify with §10.

## 9. Scenario 3: cluster processing + cluster app

1. Same bucket rules (§4). `AllowedOrigins` must list **every** app instance that will show the
   data: e.g. `https://<app-host-dev>`, `https://<app-host-prod>`, and any project instance. A
   missing origin produces CORS errors in only that instance.
2. Each instance's `PMTILES_ALLOWED_ORIGINS` must contain the bucket origin.
3. Workflow pods write to S3 through **IRSA**: the Argo workflow ServiceAccount is annotated with
   an IAM role that can write the data prefixes. The app pod has its own IRSA role for
   `<private-bucket>/reports/*`. See [AWS EKS](aws-eks.md) and
   [Cluster (Flux + Argo)](../10-components/cluster-flux-argo.md).
4. Store `CSDR_API_KEY` as a Kubernetes Secret referenced by the workflow; set
   `CSDR_API_HOSTNAME` to the in-cluster Service or `https://<app-host>` (§6). One key per target
   instance: keys, users and organizations are per database.
5. Registering the same outputs in several instances is allowed: run the registration step once
   per instance with that instance's hostname and key. The data files are shared; the rows are not.
6. Verify with §10.

## 10. Verification checklist

Run from any machine; replace placeholders.

1. **URL is HTTPS and public.** Get the run and resolve its URLs:

   ```bash
   curl -s -H "x-api-key: <api-key>" https://<app-host>/api/v0/dataset-run/<run-id> \
     | python3 -c 'import json,sys; d=json.load(sys.stdin)["data"]; print(d["dataType"], d["dataUrl"], d.get("dataPmtilesUrl"), d["provenanceUrl"])'
   ```

   Rewrite any `s3://<bucket>/<key>` to `https://<bucket>.s3.amazonaws.com/<key>`. A local path or
   `http://localhost` means the browser cannot load it.
2. **Anonymous range read with CORS.**

   ```bash
   curl -sI -H "Origin: https://<app-host>" -H "Range: bytes=0-15" \
     https://<data-bucket>.s3.amazonaws.com/<key>
   ```

   Expect `206 Partial Content`, `Access-Control-Allow-Origin: https://<app-host>`,
   `Content-Range`, and `Access-Control-Expose-Headers` including `etag`. A 403 without CORS
   headers means the object is not public; 200 without `Access-Control-Allow-Origin` means CORS
   does not list the origin.
3. **Preflight.**

   ```bash
   curl -si -X OPTIONS -H "Origin: https://<app-host>" \
     -H "Access-Control-Request-Method: GET" -H "Access-Control-Request-Headers: range" \
     https://<data-bucket>.s3.amazonaws.com/<key> | head -12
   ```

   Expect 200 with `Access-Control-Allow-Headers: range`.
4. **PMTiles origin allowed.** A successful run create proves it. To test without creating a run,
   compare the resolved origin with the instance's `PMTILES_ALLOWED_ORIGINS` character by character.
5. **Run is registered in the right organization.** `GET /api/v0/dataset/<dataset-id>/runs` lists
   it; a 404 or empty list with a valid key usually means a different active organization.
6. **Open the run page** `https://<app-host>/console/dataset/run/<run-id>` with the browser
   developer tools Network tab open. Look for failed requests to the bucket host (CORS or 403) or
   a missing map (wrong `dataType`, or `geoparquet` without `dataPmtilesUrl`).
7. **Latest version.** If the run should appear in the data library bounds search or be made
   public, call `POST /api/v0/dataset-run/<run-id>/set-as-main-run` (and for products,
   `POST /api/v0/product-run/<run-id>/refresh-summary`).

## Related

- [Web app](../10-components/web-app.md)
- [Processing toolkit](../10-components/processing-toolkit.md)
- [Deployment tiers](deployment-tiers.md)
- [Local development](local-development.md)
- [Single VM](single-vm.md)
- [AWS EKS](aws-eks.md)
- [Secrets and identity](secrets-and-identity.md)
- [Compute placement](../30-processing/compute-placement.md)
- [Running a workflow](../30-processing/running-a-workflow.md)
- [Publishing workflows with provenance](../30-processing/publishing-workflows-with-provenance.md)
- [Example bucket and app files](../../examples/app/README.md)
