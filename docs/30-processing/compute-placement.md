# Compute placement: cluster, VM or local

**Purpose.** Give a decision procedure for where a processing step should run, and the rules that
make off-cluster work legitimate in the provenance record.
**Read this when** you are about to launch a job, design a workflow, or add queue-driven work to a
deployment.

## The principle

The catalogue does not care where a step ran. It cares that the step ran from a known image or
commit, wrote its outputs where the app can read them, and was registered with a complete
provenance record. Kubernetes is a tool for fan-out and for memory you do not have elsewhere. It is
not a requirement for correctness, and it is a poor fit for small, frequent or trivial work.

## What happened on the reference cluster

Measured from the Argo log archive and cluster state on 2026-11-24. No private identifiers are
needed to understand it.

**Public pipelines.** About 300 product runs produced about 162,000 pods. 134,906 of them were
`process-geometry` pods, one per boundary per year. In a random sample of 292 of those pods, the
median time between first and last log line was 9 seconds, 79 percent did under 30 seconds of work,
and the 99th percentile was about 20 minutes. Each pod pulled an 855 MB image with
`imagePullPolicy: Always`, scheduled on a spot node and started a Dask cluster. The work was real
and the cluster was the right place for it, but the unit of work was far too small.

**A derived project's queue workers.** Four `CronWorkflow`s polled the app's API every one or two
minutes to ask whether any user-approved item was waiting. In about 4.5 days they ran 8,686 pods:
8,644 succeeded and 42 failed. In the one queue whose logs were archived, 6,267 of 6,278 runs
(99.8 percent) printed a single line saying there was nothing to do. Exactly one scheduled run did
real work: it indexed one STAC item in about five seconds. The other queues' pods ran five to twelve
seconds each when they had work. These pollers caused 36 of the 47 node launches in the preceding
four days. All 42 failures were infrastructure friction: evictions on nodes whose root disk was far
smaller than configured, a 240 second deadline spent mostly pulling an 800 MB image onto a cold node,
HTTP 503 from the app during its own rollout, and nodes too small to schedule on. None were
scientific failures.

Both patterns have the same root cause: the scheduler was used as the unit of work.

## Decision procedure

Apply to each step of a workflow, not to the workflow as a whole.

```mermaid
flowchart TD
  A[Step to run] --> B{Is it waiting for work<br/>rather than doing work?}
  B -- yes --> P[Long-running poller next to the app<br/>Deployment or VM process<br/>never a per-minute cron]
  B -- no --> C{Expected wall time<br/>under about 2 minutes<br/>and memory under 2 GiB?}
  C -- yes --> D{Needs a secret or network<br/>only available in the cluster?}
  D -- no --> L[Run off-cluster: operator machine or VM<br/>Register via API with provenance]
  D -- yes --> J[One Kubernetes Job or Argo step,<br/>not a fan-out]
  C -- no --> E{Is it one unit, or many<br/>independent units?}
  E -- one --> F{Fits the largest VM<br/>you are willing to run?}
  F -- yes --> V[VM or single Argo step]
  F -- no --> K[Argo step with sized requests]
  E -- many --> G[Argo fan-out,<br/>batched so each pod does<br/>minutes of work, not seconds]
```

### Placement table for the toolkit's commands

| Command | Profile | Place |
|---|---|---|
| `provenance dataset`, `provenance product`, `helpers *`, `version` | Seconds, one HEAD, one JSON write, a few POSTs | Anywhere. Off-cluster is fine. |
| `provenance geometry --post-geometry-outputs` | Seconds to minutes; large WKB payloads in batches of 50 | Anywhere with a stable network path to the API. |
| `products list-geometries-years`, `products consolidate` | Light; latency-bound sequential reads | Anywhere. |
| `stac index`, `ace index`, `seagrass index`, `gmw index` | Light; STAC paging and a parquet write | Anywhere. |
| `*cache*` commands | Network I/O; some hold the download in memory | Anywhere with bandwidth. |
| `convert zip-to-parquet`, `buildings index` | Moderate; zip in memory, tippecanoe | VM or a single Argo step. |
| `aca index` | Moderate to heavy memory | VM or a single Argo step. |
| `gmw extract`, `aca extract` | Heavy memory (whole zip in memory, up to about 16 GiB) | Argo step with explicit memory requests, or a large VM. |
| `products process-geometry` | The only Dask step. Per boundary per time point; seconds for small boundaries, tens of minutes for the largest | Argo fan-out, **batched**. Laptop only for single boundaries at coarse resolution. |
| Queue workers (`* worker`) | Mostly idle; seconds of work when there is work | Long-running poller with `--poll-seconds`, as a Deployment with tight requests and no cloud identity, or a VM process. |
| Proposed (PR #171): `convert vector-to-geoparquet` | Moderate; the selection is held in memory | VM or a single Argo step. |
| Proposed (PR #172): `convert raster-to-stac` | I/O-bound and windowed; never holds the raster in memory; disk for one staged copy of a remote source | VM or a single Argo step with disk for the source. |
| Proposed (PR #172): `products process-geometry` with zonal families | As `process-geometry`, plus a 1-byte boundary mask per cell of the loaded grid | Argo fan-out, batched. Size memory for the largest geometry, or exclude it. |
| Proposed (PR #173): `products vector-aggregate` | SedonaDB per boundary, like the vector area path | Argo fan-out batched with `--geometry-ids`, or one VM process with `--all-geometries` for small sets. |
| Proposed (PR #171, PR #173): `helpers indicator-families`, `products bind-regions`, `products prepare-precomputed` | Light | Anywhere. |

Rows marked Proposed describe open pull requests to `csdr-cloud-spatial`, checked on 2026-11-26 at their heads: #171 at `5f06c59`, #172 at `c647c38`, #173 at `b1ce337` ([summary](../10-components/processing-toolkit.md#14-proposed-changes-in-open-pull-requests-checked-2026-11-26)).

### Batching rule for fan-out

Size each pod to **minutes** of work. For `process-geometry`, that means one pod per boundary
across all years, or N boundaries per pod, instead of one pod per boundary per year. At `f6cda09`
the CLI takes one geometry and one datetime filter per invocation, so batching is a loop inside the
pod's command (a shell loop or a small driver). Keep the retry escalation of memory per pod, and
size `activeDeadlineSeconds` to the largest boundary, because retries escalate memory but not the
deadline.

Proposed in csdr-cloud-spatial PR #171 (checked 2026-11-26 at `5f06c59`): a multi-geometry option.
`products list-geometries-years --batch-size N` emits `[{"year": "<y>", "ids": "<id1>,...,<idN>"}]`,
and `products process-geometry --geometry-ids <ids>` runs one batch in one process and one Dask
client, writes one output per geometry and, under `--no-overwrite`, skips the ones already written,
so a retried pod resumes. In Argo, `withParam` over that list maps each item to one pod with
`--geometry-ids "{{item.ids}}"` and `--datetime-string-match "{{item.year}}"`; see the untested
sketch [products-engine-batched.example.yaml](../../examples/argo/products-engine-batched.example.yaml).
`products vector-aggregate` (PR #173) takes the same `--geometry-ids`. Size memory and the deadline
for the largest geometry in a batch.

### Queue rule

Never poll with a `CronWorkflow` at one or two minute intervals. Queue workers (`csdr <kind> worker`
in a derived toolkit; the public toolkit at `f6cda09` ships none) accept `--poll-seconds`; run one
Deployment per worker type with that flag, requests of about 250m
CPU and 512 MiB, no IRSA, and the workload key from a Secret. If you want the cluster to do nothing
when there is nothing to do, have the app submit a Workflow when an item is enqueued (Argo API or an
Argo Events webhook) rather than having the cluster ask every minute.

The copyable form, with SIGTERM grace, heartbeat liveness, quiet idle logging and the request-budget
arithmetic for `--poll-seconds`, is [worker-deployment.yaml](../../examples/flux/worker-deployment.yaml).
The derived project above now runs its source-import queues as Deployment pollers at
`--poll-seconds 60` (checked 2026-11-24); the heartbeat and quiet-idle flags arrive with its next
worker image.

## Recording off-cluster work correctly

Off-cluster work is legitimate when the record is the same. The rules:

1. **Run from a published image or a pushed commit.** Set `IMAGE_TAG` to the image you ran (or a
   local tag that names the commit) and `IMAGE_REPO` to
   `https://github.com/<org>/csdr-cloud-spatial/tree/<commit>/`. Never register a run from
   uncommitted code; the provenance link would point at code that does not exist.
2. **Write outputs where the app's browser clients can read them.** For anything the console must
   render, that is the public prefix of the deployment's data bucket with CORS. A run that points at
   a local path is valid in the database but renders no maps or file previews.
3. **Run the provenance step, always.** It writes the `*.provenance.json` beside the data and
   posts the run and outputs. Pass `--workflow-dag` explicitly when steps ran in different
   processes or machines, because the step files live in `/tmp/provenance-steps/` of each process.
4. **Describe the environment in `workflowDagSimple`.** The methods list is free text; say "run on
   operator VM from image X" when it was.
5. **Then do the two calls the toolkit does not make:** `POST .../set-as-main-run` and
   `POST /api/v0/product-run/{id}/refresh-summary`, and set visibility. Off-cluster or on, these are
   required for the product to appear and to be publishable.
6. **Keep the same storage layout** (`<kind>/<slug>/<version>/...`) so that later cluster runs and
   earlier VM runs sit side by side.

Provenance from an operator machine then reads exactly like provenance from Argo: same fields, same
step list, same image reference. The `workflowDag` steps carry the command and the source function
with a link to the commit, which is what makes the record auditable.

## Cost and friction controls on the cluster

- Pin the toolkit image by tag or digest and use `imagePullPolicy: IfNotPresent`.
- Set resource requests on every step, including trivial ones, so scheduling is predictable.
- Request `ephemeral-storage` for Dask steps so spill space is accounted for.
- Verify the node root volume size actually applied by the node class. The reference nodes
  reported about 19 GiB while the configuration asked for 120 GiB, which is the likely cause of
  the disk-pressure evictions (inference from node state; verify in Terraform).
- Enable the Argo workflow archive so history survives `ttlStrategy`.
- Use `karpenter.sh/do-not-disrupt` on batch pods and a consolidation delay long enough that a
  per-minute job does not create a launch, pull, evict cycle.

## Related

- [running-a-workflow.md](running-a-workflow.md)
- [workflow-templates.md](workflow-templates.md)
- [../20-deployment/deployment-tiers.md](../20-deployment/deployment-tiers.md)
- [../10-components/processing-toolkit.md](../10-components/processing-toolkit.md)
- [../10-components/cluster-flux-argo.md](../10-components/cluster-flux-argo.md)
