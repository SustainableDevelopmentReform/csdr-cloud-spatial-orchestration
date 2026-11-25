# Argo examples

**Purpose.** Generic, copyable Argo `WorkflowTemplate`s that run the `csdr` toolkit, plus the
catalogue API Secret they read and a worked example of how not to poll a queue.
**Read this when** you are writing a new dataset, geometry or product workflow, or rebuilding the
`workflows/<env>/templates/` directory of a Flux repository.

The pattern, conventions and gotchas are explained in
[workflow-templates.md](../../docs/30-processing/workflow-templates.md). This page only lists the
files and how to use them.

## Files

| File | Kind | What it shows |
|---|---|---|
| [dataset-template.yaml](dataset-template.yaml) | `WorkflowTemplate` | Dataset, STAC-items variant: `csdr stac index` then `csdr provenance dataset`. |
| [geometry-template.yaml](geometry-template.yaml) | `WorkflowTemplate` | Geometry: `helpers create-run-id`, `eez cache`, `convert zip-to-parquet --create-pmtiles`, `provenance geometry --post-geometry-outputs`. |
| [product-wrapper-template.yaml](product-wrapper-template.yaml) | `WorkflowTemplate` | Product wrapper for one (dataset, geometry) pair. Data only. Calls the engine with `templateRef`. |
| [products-engine-template.yaml](products-engine-template.yaml) | `WorkflowTemplate` | Products engine for one dataset family: run id, list, fan-out `process-geometry` with retry-escalated memory, consolidate, provenance with `sprig.replace`. |
| [products-engine-batched.example.yaml](products-engine-batched.example.yaml) | `WorkflowTemplate`, untested sketch | The products engine with batched fan-out, using options proposed in csdr-cloud-spatial PR #171 (checked 2026-11-26 at `5309b77`): `list-geometries-years --batch-size`, then `process-geometry --geometry-ids {{ item.ids }}`. Needs an image built from that branch; not valid against `f6cda09`. |
| [catalogue-api-secret.example.yaml](catalogue-api-secret.example.yaml) | `Secret` | Skeleton of `argo/csdr-api` with keys `csdr-api-hostname` and `csdr-api-key` (mapped to env `CSDR_API_HOSTNAME`, `CSDR_API_KEY`). Terraform creates it from Secrets Manager `<proj>/<env>/argo/csdr-api` in the reference setup. Never commit a filled copy. |
| [cronworkflow-poller.example.yaml](cronworkflow-poller.example.yaml) | `CronWorkflow`, `Deployment` | The pod-per-minute polling anti-pattern (suspended) next to a minimal sketch of a long-running poller. For the recommended, hardened form copy [../flux/worker-deployment.yaml](../flux/worker-deployment.yaml) instead (checked 2026-11-24). |

**Queue workers are not Argo objects.** Run them as long-running Deployment pollers, applied by
the tenant's own Flux Kustomization, using [../flux/worker-deployment.yaml](../flux/worker-deployment.yaml).
Keep `CronWorkflow`s for real schedules of an hour or more (checked 2026-11-24).

## Placeholders

| Placeholder | Replace with |
|---|---|
| `<registry>` | Container registry path that holds the toolkit image, e.g. an ECR repository URI prefix. |
| `<pinned-tag>` | An immutable toolkit image tag. Better: replace `:<pinned-tag>` with `@sha256:<digest>`. |
| `<data-bucket>` | The public-read bucket for processed data (see [CONTRIBUTING.md](../../CONTRIBUTING.md)). |
| `<dataset-name>`, `<geometry-name>` | Short kebab-case names. They become template names and S3 prefixes. |
| `<dataset-uuid>`, `<geometry-uuid>`, `<product-uuid>` | IDs of records that already exist in the app. Create them first. |
| `<dataset-run-id>`, `<geometries-run-id>` | Run ids of the upstream runs a product consumes. Read them from the upstream provenance JSON or the app. |
| `<asset-key>` | The STAC asset key of the raster variable. Used as `indicator-name` and `indicator-path-name`. |
| `<indicator-id>` | ID of the indicator record in the app. |
| `<app-host>`, `<api-key>` | App hostname and an app API key (Secret only). |
| `<proj>`, `<worker-image>`, `<worker-cli>`, `<digest>` | Poller example only. |

## Use

1. Copy the closest file into `workflows/<env>/templates/` in the Flux repository and rename it to
   match `metadata.name`.
2. Replace every placeholder. `grep -n '<' <file>` must only show the `{{ }}` expressions.
3. For a product, add both the engine (once per dataset family) and the wrapper (once per
   (dataset, geometry) pair).
4. Add the file to `workflows/<env>/templates/kustomization.yaml`.
5. Check it before opening a pull request:

   ```sh
   argo lint --offline workflows/<env>/templates/<file>.yaml
   kubectl kustomize workflows/<env> > /dev/null
   ```

6. After Flux reconciles, run it as described in
   [running-a-workflow.md](../../docs/30-processing/running-a-workflow.md).

## Differences from the reference deployment

These examples deliberately differ from the reference Flux repository (checked 2026-11):

| Reference deployment | These examples | Why |
|---|---|---|
| `image-name` + `image-tag` parameters, tag `latest`, `imagePullPolicy: Always` | One `image` parameter with a pinned tag or digest, `IfNotPresent` | Reproducible runs; no ~0.85 GB pull per pod. |
| `create-run-id` has no resource requests | Requests on every step | Scheduler can pack pods correctly. |
| `ttlStrategy.secondsAfterCompletion: 300`, no workflow archive | 1 day, plus `archive: true` in the controller | Run history survives. |
| Geometry template hard-codes file names | `zip-file-name`, `internal-shapefile`, `output-stem` parameters | One edit point per geometry. |

## Related

- [../../docs/30-processing/workflow-templates.md](../../docs/30-processing/workflow-templates.md)
- [../../docs/30-processing/running-a-workflow.md](../../docs/30-processing/running-a-workflow.md)
- [../../docs/30-processing/compute-placement.md](../../docs/30-processing/compute-placement.md)
- [../../docs/10-components/cluster-flux-argo.md](../../docs/10-components/cluster-flux-argo.md)
- [../flux/README.md](../flux/README.md)
