# Single VM deployment

**Purpose.** Run the app and the processing on one virtual machine with object storage, as a
production-grade deployment for modest workloads.
**Read this when** the Kubernetes tier is more than you need, or you want processing capacity next
to the app without a cluster.

The reference deployment does not run this tier today (checked 2026-11). Everything here follows
from the app's documented runtime contract and the toolkit's behaviour; it is the same software.

## Shape

```mermaid
flowchart LR
  U[Users] -->|HTTPS| C[Caddy or nginx<br/>TLS, routes /api to :4000 and / to :3000]
  C --> A[App container<br/>single-file image]
  A --> P[(Postgres + PostGIS<br/>managed or local)]
  A -->|report PDFs| S3[(S3 bucket)]
  W[Worker: csdr CLI<br/>cron, timer, or long-running poller] -->|writes data + provenance| S3
  W -->|POST runs, x-api-key| A
  U -->|browser fetches data files| S3
```

## Sizing

| Component | Starting point | Notes |
|---|---|---|
| VM | 4 vCPU, 16 GiB, 100 GiB disk | The app wants about 2 GiB. `process-geometry` wants 2 to 8 GiB per task at 10 m resolution; `gmw extract` holds a whole zip in memory; `aca extract` can need 16 GiB for the largest regions. Scale the VM to your largest single step, not to the app. |
| Postgres | Managed Postgres 17 with PostGIS, smallest burstable class | The DB role must be able to `CREATE EXTENSION postgis` and `pg_trgm`, or create them beforehand. |
| Bucket | One bucket, `public/` prefix with anonymous read and CORS; `private/` prefix for report PDFs and anything else | See [connecting-the-app-to-data.md](connecting-the-app-to-data.md). |
| Identity | Instance role with read/write on the bucket | No static keys on the VM. |

## Procedure

1. **Provision** the VM, a DNS A record `<app-host>`, the bucket with the CORS and public-read
   policy from `examples/app/`, and Postgres. Give the instance role `s3:GetObject`, `PutObject`,
   `DeleteObject`, `ListBucket` on the bucket.
2. **Install** Docker and Compose. Pull the app image from your registry (build it from
   `csdr-cloud-spatial-app` with the publish workflow, or `docker build -f docker/single-file.Dockerfile`).
3. **Configure** the app from `examples/app/app.env.example`. The values that differ from the local
   file: `NODE_ENV=production`, `APP_URL=https://<app-host>`, `AUTH_BASE_URL=https://<app-host>`,
   `TRUSTED_ORIGINS=https://<app-host>`, database settings with `DATABASE_SSL_MODE=require`,
   `S3_BUCKET_NAME` and `AWS_REGION` with no static S3 keys, `AUTH_EMAIL_MODE=smtp` with real SMTP,
   `PMTILES_ALLOWED_ORIGINS=https://<data-bucket>.s3.amazonaws.com`,
   `ACCESS_CONTROL_ALLOW_ANONYMOUS_PUBLIC=true` if the instance is a public explorer, and a fresh
   `BETTER_AUTH_SECRET`.
4. **Migrate and seed** before first start: run the image once with
   `cd /app/backend/migrate && node index.js`, then `cd /app/backend/seed && node index.js` with the
   `INITIAL_USER_*` variables set. The seed creates a super admin with two-factor authentication
   off; enable it on first login, because production writes require it.
5. **Start** the app and the proxy with `examples/app/docker-compose.single-vm.yml` and
   `examples/app/Caddyfile`. Caddy obtains the certificate automatically. Check
   `https://<app-host>/api/v0/healthcheck` and `/api/v0/readiness`.
6. **Create an API key** for an organisation admin user with 2FA enabled, at
   `/console/me/api-keys`. Store it on the VM as a root-readable env file, never in a repository.
7. **Install the toolkit** on the VM in a venv (`uv sync`) with GDAL and tippecanoe, or use the
   toolkit container. Set `CSDR_API_HOSTNAME=https://<app-host>`, `CSDR_API_KEY`, and
   `IMAGE_REPO`/`IMAGE_TAG` as in [local-development.md](local-development.md). For the container,
   pass the build args so the image carries its own tag and commit.
8. **Run workflows** by hand first, following
   [../30-processing/running-a-workflow.md](../30-processing/running-a-workflow.md), with
   `--target-location s3://<data-bucket>/public/...`. Then schedule recurring work with cron or
   systemd timers, or run a long-lived worker process for queue-driven work. Each scheduled job is
   one shell script that runs the same step sequence and ends with the provenance step.
9. **Back up** Postgres (managed snapshots) and enable bucket versioning on the `private/` prefix
   for report PDFs.

## Operating notes

- The app's rate limiters and auth limiters are in memory, which is fine with one replica.
- The API process renders report PDFs with Chromium and must be able to reach its own
  `APP_URL` through the proxy. Allow that hairpin.
- Rotate the API key by creating a new one, updating the env file, restarting the worker, then
  deleting the old key in the console.
- Keep the toolkit image or venv at a released commit and record which one in the provenance via
  `IMAGE_REPO`. Do not run uncommitted code against the production catalogue.
- When a single step outgrows the VM, that step alone is the candidate for the cluster. See
  [../30-processing/compute-placement.md](../30-processing/compute-placement.md).

## Related

- [deployment-tiers.md](deployment-tiers.md)
- [connecting-the-app-to-data.md](connecting-the-app-to-data.md)
- [secrets-and-identity.md](secrets-and-identity.md)
- [../10-components/web-app.md](../10-components/web-app.md)
- [../../examples/app/README.md](../../examples/app/README.md)
