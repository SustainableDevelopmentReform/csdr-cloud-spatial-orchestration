# Local development

**Purpose.** Stand up the app and the toolkit on one machine and register a real run.
**Read this when** you need a working environment to develop, test a dataset module, or verify a
change before deploying.

## Prerequisites

| Tool | Version | Why |
|---|---|---|
| Node.js | 20.17 or later | app |
| pnpm | 9.12.0 (`corepack enable` then `corepack prepare pnpm@9.12.0 --activate`) | app |
| Docker with Compose | current | PostGIS, Mailpit, SeaweedFS, Testcontainers |
| Python | 3.11 or later | toolkit |
| uv | current | toolkit dependency management |
| GDAL | 3.x | toolkit (rasterio, fiona) |
| tippecanoe | current (`brew install tippecanoe`) | PMTiles generation |
| Chromium | optional | report PDF publishing; set `PDF_BROWSER_EXECUTABLE_PATH` if needed |
| git | current | both. If the clones live in a cloud-synced folder, run `git config core.fileMode false` in each clone to avoid phantom mode changes. |

## 1. Get the public repositories

If they are not already beside this repository, clone them:

```bash
git clone https://github.com/SustainableDevelopmentReform/csdr-cloud-spatial.git
git clone https://github.com/SustainableDevelopmentReform/csdr-cloud-spatial-app.git
```

## 2. Run the app

```bash
cd csdr-cloud-spatial-app
pnpm install
cp .env.example.local .env
docker compose -f docker-compose-dev.yml up -d
pnpm migrate
pnpm seed
pnpm dev
```

Services: web `http://localhost:3000`, API `http://localhost:4000`, Mailpit `http://localhost:8025`,
PostGIS `localhost:5431`, SeaweedFS S3 `http://localhost:8333`. The seed creates the super admin
from `INITIAL_USER_EMAIL` and `INITIAL_USER_PASSWORD` in `.env` (defaults are in the example file)
plus a sample dataset, boundary set and product.

Local defaults that matter: `ACCESS_CONTROL_ALLOW_ANONYMOUS_PUBLIC=true`,
`ACCESS_CONTROL_ALLOW_INSECURE_DEV_MFA_BYPASS=true` (only effective because `pnpm dev` runs with
`NODE_ENV=development`), `DEV_USE_INTERNAL_BACKEND_URL_IN_FRONTEND=true` so the browser calls
`:4000` directly.

Create an API key: sign in at `http://localhost:3000`, open `/console/me/api-keys`, create a key with
no expiry. Keep it for `CSDR_API_KEY`.

API documentation for your instance: `http://localhost:4000/api/v0/scalar`.

## 3. Install the toolkit

```bash
cd ../csdr-cloud-spatial
uv sync                      # installs the package and the dev dependency group
source .venv/bin/activate
csdr --help
```

Do not use `pip install -e ".[dev]"`; the dev dependencies are a `uv` dependency group, not an
extra (checked 2026-11, `csdr-cloud-spatial@f6cda09`).

Environment for a local run:

```bash
export CSDR_API_HOSTNAME=http://localhost:4000
export CSDR_API_KEY=<api-key>
# Mandatory for provenance even locally; point at the commit you are running:
export IMAGE_REPO=https://github.com/SustainableDevelopmentReform/csdr-cloud-spatial/tree/$(git rev-parse HEAD)/
export IMAGE_TAG=local-$(git rev-parse --short HEAD)
# Only if you read from or write to real S3:
export AWS_PROFILE=<profile>   # or AWS_ACCESS_KEY_ID / AWS_SECRET_ACCESS_KEY / AWS_SESSION_TOKEN
export AWS_DEFAULT_REGION=<region>
export AWS_NO_SIGN_REQUEST=YES # for GDAL reads of public COGs
```

If `IMAGE_REPO` is unset, every command fails at its last step after doing its work, with an error
that mentions `COMMIT`. Set it first.

## 4. Where data goes locally

Any `--target-location` that is not `s3://` or `http(s)://` is a local path. The Makefile's
`*-local` targets write under `./cache/{datasets,geometries,products}/...`. For zipped raster
sources (`gmw extract`), the target must be an absolute path so STAC item hrefs resolve.

Local data has one consequence for the app: the console's maps and explore tables fetch files over
HTTPS from the URL on the run, so **runs that point at local paths render tables and charts from
the database but not maps or file previews**. The local SeaweedFS instance does not help here: the
app rejects PMTiles URLs that are `http://` or point at `localhost`, and the toolkit has no option
for a custom S3 endpoint (checked 2026-11). If you need map rendering locally, write outputs to a
real S3 bucket with a public prefix and CORS as described in
[connecting-the-app-to-data.md](connecting-the-app-to-data.md), and point the local app at it.

## 5. Register one run end to end

Follow [../30-processing/running-a-workflow.md](../30-processing/running-a-workflow.md). The short
version with the Makefile:

```bash
# create a Geometries entry in the console first and copy its id into the Makefile target, then:
make geometry-eez-cache-local
make geometry-eez-convert-local
make geometry-eez-provenance-local-db      # posts the run and its outputs to localhost:4000
```

Then, in the console, open the new geometries run and click **Set as latest version**, or call
`POST /api/v0/geometries-run/<run-id>/set-as-main-run` with your key.

## 6. Run the toolkit container locally

```bash
docker buildx build . --platform linux/amd64 \
  --build-arg DOCKER_IMAGE=local/csdr-cloud-spatial:dev \
  --build-arg COMMIT=$(git rev-parse HEAD) \
  --tag csdr-cloud-spatial:dev
docker run --rm -it \
  -e CSDR_API_HOSTNAME=http://host.docker.internal:4000 -e CSDR_API_KEY=$CSDR_API_KEY \
  -e AWS_ACCESS_KEY_ID -e AWS_SECRET_ACCESS_KEY -e AWS_SESSION_TOKEN -e AWS_DEFAULT_REGION \
  csdr-cloud-spatial:dev sh -c "make geometry-eez-cache-local"
```

The build args populate `IMAGE_TAG` and `IMAGE_REPO` inside the image. Without them, provenance
fails with "unknown" image values. The image hard-codes the x86_64 AWS CLI, hence `--platform`.

## 7. Tests

```bash
# app
pnpm turbo lint typecheck test:unit      # backend tests use Testcontainers; Docker must be running
# toolkit
pytest                                   # some provenance tests need IMAGE_REPO/IMAGE_TAG set
```

## Related

- [deployment-tiers.md](deployment-tiers.md)
- [connecting-the-app-to-data.md](connecting-the-app-to-data.md)
- [../10-components/processing-toolkit.md](../10-components/processing-toolkit.md)
- [../10-components/web-app.md](../10-components/web-app.md)
- [../60-playbooks/playbook-local-end-to-end.md](../60-playbooks/playbook-local-end-to-end.md)
