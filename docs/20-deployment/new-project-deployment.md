# Deriving your own project deployment

**Purpose.** The decision procedure and checklist for standing up a project-specific deployment of
the framework: which repositories to create, what to configure versus fork, and what to add to the
infrastructure and GitOps layers.
**Read this when** a new project, client or team wants its own instance, data, branding or
ingestion workflow.

## Why this document exists

A derived project was built on the framework in late 2026 by an agent team. It worked, but the
team discovered the shape of the problem gradually rather than from a map: project code started on
branches of the public repositories, a first candidate image was pushed to the shared public
registry, and only on day five did the team create private repositories, dedicated registries and
CI identities, archive the earlier history and start again. The conventions that emerged late are
written down here so the next deployment starts with them.

## Step 0: decide on day zero

Answer these before writing any code.

| Question | If yes | If no |
|---|---|---|
| Will any project code, data, fixtures, copy or branding be private? | Create private repositories now (step 1). | Deploy from the public images with configuration only (step 2a). |
| Will the interface need new pages, tables or workflows? | Fork the app (step 2b). | Configure the public app. |
| Will processing need new source connectors or methods? | Fork the toolkit (step 2c). | Use the public image. |
| Will it share an existing cluster and database? | Follow the tenant pattern (steps 3 and 4). | Stand up a new environment with [aws-eks.md](aws-eks.md) or [single-vm.md](single-vm.md). |
| Who owns the catalogue API key and the worker keys? | Name a workspace admin with 2FA. | Stop; nothing can be registered without one. |

## Step 1: repositories

GitHub cannot make a private fork of a public repository. Mirror instead:

```bash
git clone --bare https://github.com/<org>/csdr-cloud-spatial-app.git
cd csdr-cloud-spatial-app.git
git push --mirror git@github.com:<org>/csdr-cloud-spatial-app-<proj>.git
```

Then in the new repository:

1. Add the public repository as a fetch-only remote named `upstream`. Document "never push to
   upstream" in `AGENTS.md`.
2. **Disable the inherited publish workflows** in repository settings immediately. A mirrored repo
   carries upstream's workflows, which will try to publish to the shared registry.
3. Protect `main`. Use branches named `<proj>/<topic>`.
4. Add `.claude`, `.codex`, `.cursor` to `.gitignore`, and add an `AGENTS.md` (see the template at
   the end).
5. Plan the upstream sync now: a weekly `git fetch upstream && git merge upstream/main` or rebase,
   with a migration-numbering strategy (step 2b).

Naming: `csdr-cloud-spatial-<proj>` for the toolkit, `csdr-cloud-spatial-app-<proj>` for the app.

## Step 2: configure or fork

### 2a. Configuration only

A project instance of the public app needs only: its own hostname, database, secrets, SMTP
identity, `TRUSTED_ORIGINS`, `PMTILES_ALLOWED_ORIGINS`, `ACCESS_CONTROL_ALLOW_ANONYMOUS_PUBLIC`
policy, and the workflow parameters pointing at its own bucket prefix. No repository is needed
beyond the infrastructure additions in steps 3 and 4.

### 2b. Forking the app

Keep these boundaries, which the derived project kept and which made its fork mergeable:

- **No new analytical object types.** Receipts for submissions, source requests and imports are
  operational tables. User-contributed data always lands as ordinary dataset/run or
  product/run/output records with `provenanceJson`, `workflowDag` and `workflowDagSimple`.
- **Additive migrations only.** The fork's migrations will collide by number with future upstream
  migrations (upstream was at 0041; the fork went to 0050). Either upstream the shared tables early
  or agree a namespace and rebase on every sync.
- **Every feature behind a flag that defaults off**, and ship the reader image before the writers,
  so a rollback image can still read new tables.
- **Branding is presentation only.** Prefer a brand profile configuration object (name, copy,
  assets, navigation groups, feature defaults) selected by an environment variable over
  `if (brand === 'x')` checks scattered through components. The latter does not scale to a second
  project.
- **Preserve the contract**: schemas package, server routes, auth headers, DB schema. See
  [../40-app-customisation/api-and-data-contract.md](../40-app-customisation/api-and-data-contract.md).

Details: [../40-app-customisation/customising-the-interface.md](../40-app-customisation/customising-the-interface.md).

### 2c. Forking the toolkit

Put project connectors in their own modules (`csdr/<proj>_*.py`, `cli_<proj>.py`) registered with
`add_typer`. Keep generic fixes in generic files and upstream them promptly; a derived project
fixed four correctness bugs that the public repository still has. Pin the GDAL base image by
digest, build a `test` target, and publish from `workflow_dispatch` on protected `main` only.

## Step 3: infrastructure additions (Terraform)

One pull request per item, in project-named files, opt-in variables defaulting to off. See
[shared-infra-change-management.md](shared-infra-change-management.md).

| Addition | Notes |
|---|---|
| Delegated subdomain and certificate | Some modules read the zone at plan time; apply the subdomain first. |
| SES identity and SMTP user for the project hostname | |
| App instance (`web_app` module): namespace, secret, IRSA service account, docs bucket | |
| Private bucket (versioned, no public access) and, if needed, a public preview bucket with CORS limited to the project origin | **Never write project data to the shared public bucket.** |
| Grants: the Argo workflow SA and the app SA get read/write on the project buckets | By prefix, not per object version. |
| ECR repositories, one per derived image, immutable tags, scan on push, lifecycle policy | Rule 1 protects release tags; every digest Flux deploys must stay inside the keep-newest window. See [infrastructure-terraform.md section 10.3](../10-components/infrastructure-terraform.md#103-recommended-design). |
| GitHub OIDC role per derived repository | Trust the exact `repo:<org>/<repo>:ref:refs/heads/main` subject, or the immutable repository-ID subject format; push to its own repository only. |
| Worker namespace `<proj>-<tenant>-workers-ns` and worker key Secrets: Secrets Manager to Kubernetes Secret with a precondition on hostname, organisation and credential type | Opt-in. The worker Deployments run there with no cloud identity. |

Recommended for a rebuild: a `tenant` module that creates all of the above from one map entry, so a
new project is one block in a tfvars file and one apply of a tenant-scoped state. The rebuild layout
in `examples/terraform/repo-layout.md` gives each tenant its own stack under
`envs/<env>/tenants/<tenant>/`, reading the `core` and `platform` stacks through remote state, so a
tenant plan never touches shared resources.

## Step 4: GitOps additions (Flux)

In the Flux examples the derived project's code is `<tenant>` and the platform's is `<proj>`, so
tenant names read `<proj>-<tenant>-...`. A derived project deployment uses this shape (checked
2026-11-24).

| Addition | Notes |
|---|---|
| `tenants/<tenant>/app/{base,<env>}/` | Copy the closest existing instance. Pin the image by digest. Set `ACCESS_CONTROL_ALLOW_ANONYMOUS_PUBLIC` deliberately. Harden from the start: 2 replicas, `maxSurge: 1` and `maxUnavailable: 0`, liveness on `/api/v0/healthcheck` and readiness on `/api/v0/readiness`, a PodDisruptionBudget with `minAvailable: 1`, preferred pod anti-affinity on the hostname. |
| `tenants/<tenant>/app/migrate/` | The migrate Job, named with the first 12 hex characters of the image digest ([app-migrate-job.yaml](../../examples/flux/app-migrate-job.yaml)). The app image does not migrate on start-up. |
| `clusters/<env>/<tenant>.yaml`: three Kustomizations | `<tenant>-app-migrate` -> `<tenant>-app` -> `<tenant>-workers`, each with `dependsOn`, `prune: true` and `wait: true` ([tenant-kustomizations.yaml](../../examples/flux/tenant-kustomizations.yaml)). The Job completes before the Deployment rolls to the image that needs the new schema; the tenant's health never blocks the shared apps. If the tenant already runs under a shared Kustomization, follow the ownership-handover rule in [cluster-flux-argo.md](../10-components/cluster-flux-argo.md#multi-tenant-lessons) (item 7). |
| `tenants/<tenant>/workers/` | Queue work. Do **not** add a per-minute `CronWorkflow`. One long-running Deployment poller per worker kind ([worker-deployment.yaml](../../examples/flux/worker-deployment.yaml)) in the Terraform-created namespace `<proj>-<tenant>-workers-ns`, or submit on demand. See [../30-processing/compute-placement.md](../30-processing/compute-placement.md). |
| Tenant `WorkflowTemplate`s (only for real pipelines) | In a tenant workflow namespace, not the shared `argo` namespace. One template per pipeline, own service account, role and binding per worker type. Override `archiveLogs` deliberately. |
| A manifest-check CI job, required on the deploy branch | Render every Kustomization and enforce the [Flux manifest-check contract](#flux-manifest-check-contract) below. |
| README and `AGENTS.md` naming the deploy branch | |

### Flux manifest-check contract

A derived project's manifest check (checked 2026-11-24) renders every Flux Kustomization with
`kubectl kustomize` on each pull request and refuses the change if any rule below fails. Write the
check from the target design, not from what is deployed today: a check that encodes the current
shape locks in its anti-patterns. Keep one refusal test per rule.

Whole repository:

- [ ] Discover the Kustomizations from `clusters/<env>/` (emulate Flux's generated
      `kustomization.yaml` if that directory has none) and render every path; a render error fails.
- [ ] No duplicate object within a Kustomization, and none across Kustomizations except an explicit,
      reviewed transition list during an ownership handover.
- [ ] No literal Secret data: no `Secret` with `data` or `stringData` outside `flux-system`.
- [ ] No `envFrom` anywhere; every environment variable is explicit.
- [ ] No `:latest` image; tenant images are pinned by digest in the tenant's own registry
      repository.
- [ ] No `CronWorkflow` that fires more often than every 60 minutes. Legacy entries, if any, sit on a
      reviewed allow-list and may only get slower.
- [ ] Tenant objects come only from tenant Kustomizations, and none sit in shared namespaces such as
      `argo`.
- [ ] The tenant chain is fixed: API version, paths, `dependsOn`, `prune`, `wait`; the app and
      migrate Kustomizations are never suspended.

App rules (tenant app Deployment):

- [ ] Replicas at least 2, `maxSurge >= 1`, `maxUnavailable: 0`, liveness and readiness probes,
      preferred anti-affinity, and a PodDisruptionBudget with `1 <= minAvailable < replicas`.
- [ ] Explicit env, Secret references only to the instance Secret, no development or MFA bypass
      flags.
- [ ] A migrate Job exists with the **same digest** as the Deployment, a name ending in the first
      12 hex characters of that digest, only the Deployment's database and auth Secret references,
      and no `app` label (so Services and the PodDisruptionBudget never select it).

Worker rules (every Deployment labelled `app.kubernetes.io/part-of: <tenant>-workers`):

- [ ] Namespace `<proj>-<tenant>-workers-ns`; a ServiceAccount with no
      `eks.amazonaws.com/role-arn`; `automountServiceAccountToken: false`; `strategy: Recreate`.
- [ ] Image pinned by digest in the tenant's toolkit repository.
- [ ] Command parsed strictly: `csdr <kind> worker [--connector <c>] --poll-seconds <n>
      [--quiet-empty] [--heartbeat-file /tmp/<file>]`, with `<n>` inside the range your rate budget
      allows; anything else is refused.
- [ ] Exactly one workload-key variable from the matching Secret; no `CSDR_API_KEY` and no AWS key
      variables; `AWS_EC2_METADATA_DISABLED=true`.
- [ ] Bounded resources (for example CPU at most 1, memory at most 2Gi) and
      `terminationGracePeriodSeconds` at least the longest item (240 s or more).
- [ ] Only an exec liveness probe that references the heartbeat file; no readiness or startup probe.
- [ ] Values the worker shares with the app (for example an allowed source URL list) equal the
      app's.

Flag and worker coherence:

- [ ] A feature flag that is off in the app implies `replicas: 0` for every worker that serves it.
- [ ] A legacy `CronWorkflow` for a queue is suspended before its worker Deployment scales above 0,
      so two consumers never poll the same queue.
- [ ] Pausing a worker while its flag is on needs a reviewed list entry, so a pause is a deliberate
      change.

## Step 5: release flow

1. Pull request to the fork; CI (lint, types, tests, build) with no cloud identity.
2. Merge to protected `main`.
3. `workflow_dispatch` publisher reuses CI at the same SHA, builds `linux/amd64` from a pinned base,
   labels source and commit, assumes the project OIDC role, pushes an immutable tag
   `<sha>-<run>-<attempt>`, reads the digest back, saves a receipt.
4. **Image composition belongs in the image's repository, not the GitOps repository.** If the
   deployed image is a composition (for example the core app image plus a private bundle layered
   on top), keep its Dockerfile and publish workflow in the app repository, behind the same CI and
   an OIDC role that trusts that repository's protected branch. The GitOps repository holds
   manifests only; using it as a CI host (long-lived release branches, a role trusting a GitOps
   branch) is the pattern a derived project moved away from (checked 2026-11-24).
5. **One release pull request per release** in the Flux repository: pin the digest in the
   Deployment and the migrate Job together (a release script that rewrites both files avoids
   mistakes), set writer flags, set worker replicas, and record the verification steps in a
   checklist in the pull request body, **as one reviewed change**, not five pull requests. The
   manifest check must pass. Merging deploys in order: migrate Job, then app, then workers.
6. **Evidence goes to a private release ledger, not to git.** Receipts, test output, plan files,
   acceptance notes and incident notes go under a private object-store prefix, for example
   `s3://<private-bucket>/release-ledger/{receipts,acceptance,applies,incidents,evidence}/`. A
   prefix is enough; no repository is needed. Pull request bodies summarise and link the ledger
   paths. A derived project moved hundreds of evidence files out of git branches this way
   (checked 2026-11-24).

## Step 6: the ingestion pathway

If the project needs users to add data, read
[../30-processing/generic-data-ingestion.md](../30-processing/generic-data-ingestion.md) first.
The interim pathway a derived project built is described there generically, with its boundaries,
and the planned upstream version is noted.

## Day-zero `AGENTS.md` template for a derived repository

```markdown
# AGENTS.md
- This is a private derivative of <public repo>. `upstream` is fetch-only. Never push there.
- Deploy branch for Flux: <branch>. Merging there deploys.
- Branches: `<proj>/<topic>`. Squash-merge. Conventional commits.
- Every feature behind a `FEATURE_*` flag that defaults off. Readers ship before writers.
- Migrations are additive only. Numbering strategy: <strategy>.
- Evidence (test output, screenshots, acceptance) goes to <private release record>, not to git.
- Secrets never enter git. Run pre-commit secret scanning.
- Images are published only by `workflow_dispatch` from protected `main`, tagged `<sha>-<run>-<attempt>`, pinned by digest in Flux.
- Workers use workload keys from <secret>, never a person's key.
- Read ../csdr-cloud-spatial-orchestration/AGENTS.md for the framework.
```

## Checklist

- [ ] Visibility decided; private repositories created by mirror; upstream fetch-only.
- [ ] Inherited publish workflows disabled; `main` protected; `AGENTS.md` added.
- [ ] ECR repositories and OIDC roles exist before the first project image is built.
- [ ] Subdomain, certificate, SES identity, app instance, buckets, grants applied in tenant files.
- [ ] Flux overlay added under its own `Kustomization` chain (migrate Job, app, workers), image
      pinned by digest, app hardened (2 replicas, surge 1 / unavailable 0, probes, PDB).
- [ ] Workspace admin with 2FA named; catalogue API key and worker keys issued and stored.
- [ ] Manifest-check CI in the GitOps repository enforcing the contract above, required on the deploy
      branch.
- [ ] Feature flags default off; migrations additive; brand as configuration.
- [ ] Queue work runs as a Deployment poller or on demand, not as a per-minute cron.
- [ ] Workload key expiry dates recorded and rotation scheduled
      ([secrets-and-identity.md](secrets-and-identity.md#workload-key-expiry-and-rotation)).
- [ ] Image composition, if any, built in the image's repository; evidence in a private release
      ledger, not git.
- [ ] Upstream sync cadence agreed; generic fixes upstreamed.

## Related

- [shared-infra-change-management.md](shared-infra-change-management.md)
- [secrets-and-identity.md](secrets-and-identity.md)
- [../10-components/infrastructure-terraform.md](../10-components/infrastructure-terraform.md)
- [../10-components/cluster-flux-argo.md](../10-components/cluster-flux-argo.md)
- [../40-app-customisation/customising-the-interface.md](../40-app-customisation/customising-the-interface.md)
- [../60-playbooks/playbook-new-project-deployment.md](../60-playbooks/playbook-new-project-deployment.md)
