# Examples: deploying the web app and exposing data to it

**Purpose:** Ready-to-adapt files for running the `csdr-cloud-spatial-app` single-file image on
Kubernetes or a single VM, and for configuring the data bucket so the browser can load processed
data.

**Read this when:** you deploy an app instance, or a registered run's map or table does not load
because of bucket access or CORS.

Checked 2026-11 against `csdr-cloud-spatial-app@580f2c2` (v0.3.3). All files use the placeholders
from `CONTRIBUTING.md`; replace every `<...>` before use. None contain secrets.

## Files

| File | What it is | Validated with |
|---|---|---|
| `kubernetes-deployment.yaml` | ServiceAccount (IRSA), ConfigMap, migrate Job, Deployment, Service, Ingress for the single-file image | `kubectl create --dry-run=client` |
| `docker-compose.single-vm.yml` | Single VM: app + Caddy (automatic HTTPS), one-off `migrate` / `seed` services (`tools` profile), optional PostGIS (`local-db` profile) | `docker compose config` |
| `Caddyfile` | Routes `/api/*` → `app:4000` without rewriting, everything else → `app:3000`; ACME TLS for `<app-host>` | not run (no Caddy available when written) |
| `app.env.example` | Production env template for the VM, with comments; no values for secrets | |
| `s3-cors.json` | S3 CORS configuration for the data bucket (`aws s3api put-bucket-cors`) | JSON parse |
| `s3-public-read-policy.json` | Bucket policy granting anonymous `s3:GetObject` on one prefix | JSON parse |

## Kubernetes (`kubernetes-deployment.yaml`)

1. Create the Secret `sdf-app-secrets` with keys `BETTER_AUTH_SECRET`, `DATABASE_PASSWORD`,
   `SMTP_USERNAME`, `SMTP_PASSWORD` (External Secrets or your secret tooling; see
   [Secrets and identity](../../docs/20-deployment/secrets-and-identity.md)).
2. Create the IAM role for the ServiceAccount: `s3:PutObject` and `s3:GetObject` on
   `arn:aws:s3:::<private-bucket>/reports/*`, trust policy for the cluster's OIDC provider and
   `system:serviceaccount:<namespace>:sdf-app`.
3. Replace placeholders. Set the image to an immutable tag `<ecr-registry>/<repo>:vX.Y.Z` in both
   the Job and the Deployment, and rename the Job for each release (Jobs are immutable).
4. Apply the ServiceAccount, ConfigMap and Job; wait for the Job to complete
   (`kubectl wait --for=condition=complete job/<job-name> -n <namespace> --timeout=10m`).
5. Apply the Deployment, Service and Ingress. With Flux, put the Job in a Kustomization that the
   app Kustomization `dependsOn`, or run it as a pre-deploy step; see
   [Cluster (Flux + Argo)](../../docs/10-components/cluster-flux-argo.md).
6. Check `https://<app-host>/api/v0/version` (`databaseMigrationCount` should equal the number of
   migrations in the image: 42 journal entries, `0000`–`0041`, in v0.3.3) and `https://<app-host>/api/v0/readiness`.

The database role used by the Job must be allowed to create the `postgis` and `pg_trgm` extensions
(or have them pre-created).

## Single VM (`docker-compose.single-vm.yml` + `Caddyfile` + `app.env.example`)

1. Point the DNS record for `<app-host>` at the VM. Open ports 80 and 443.
2. Attach an IAM instance role (report bucket, and data bucket write if the toolkit runs here).
3. Copy the three files to one directory. `cp app.env.example app.env`, fill it in,
   `chmod 600 app.env`. Set `APP_HOST` and `ACME_EMAIL` in the `caddy` service.
4. Log in to the registry and run migrations:
   `docker compose -f docker-compose.single-vm.yml --profile tools run --rm migrate`.
5. Start: `docker compose -f docker-compose.single-vm.yml up -d`.
6. Bootstrap the first super admin. Upstream documents only the `seed` service, which also loads
   sample data and creates the super admin with 2FA off; `docs/database.md` limits it to
   local/dev use. A production bootstrap procedure is not documented upstream (unverified); see
   [Secrets and identity](../../docs/20-deployment/secrets-and-identity.md).
7. Enable 2FA for every `org_admin` and `super_admin`; the image runs with `NODE_ENV=production`,
   so writes (including API-key writes from the toolkit) are refused without it.

Full procedure: [Single VM](../../docs/20-deployment/single-vm.md).

## Data bucket (`s3-cors.json`, `s3-public-read-policy.json`)

1. Edit `s3-cors.json`: one entry per app origin that will display the data (scheme + host, no
   trailing slash). `http://localhost:3000` is only for local development; remove it if unused.
   Public-read data is not protected by CORS, so the localhost entry does not weaken access
   control.
2. Edit `s3-public-read-policy.json`: replace `<data-bucket>` and `<public-prefix>`; add one
   `Resource` per public prefix. Keep private inputs out of these prefixes.
3. Merge with any existing configuration (both `put-*` commands replace the whole document), then:

   ```bash
   aws s3api put-public-access-block --bucket <data-bucket> \
     --public-access-block-configuration BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=false,RestrictPublicBuckets=false
   aws s3api put-bucket-policy --bucket <data-bucket> --policy file://s3-public-read-policy.json
   aws s3api put-bucket-cors --bucket <data-bucket> --cors-configuration file://s3-cors.json
   ```

4. Set `PMTILES_ALLOWED_ORIGINS=https://<data-bucket>.s3.amazonaws.com` on every app instance.
5. Verify: [Connecting the app to data §10](../../docs/20-deployment/connecting-the-app-to-data.md#10-verification-checklist).

In a Terraform-managed environment express the same policy and CORS rules in Terraform instead:
[Infrastructure (Terraform)](../../docs/10-components/infrastructure-terraform.md).

## Related

- [Web app](../../docs/10-components/web-app.md)
- [Connecting the app to data](../../docs/20-deployment/connecting-the-app-to-data.md)
- [Single VM](../../docs/20-deployment/single-vm.md)
- [AWS EKS](../../docs/20-deployment/aws-eks.md)
- [Local development](../../docs/20-deployment/local-development.md)

## Naming note

These standalone manifests use the resource names `sdf-app` and `sdf-app-secrets`. The Flux examples in
[`../flux/app-instance/`](../flux/app-instance/) use `<instance>-web-app` and the Terraform-seeded secret
`<proj>-<instance>-web-app-secret`, matching the Terraform-to-Flux contract. Use the Flux naming when the
instance is managed by Flux; use these files for a cluster without Flux.
