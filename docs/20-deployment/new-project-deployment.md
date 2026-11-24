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
| ECR repositories, one per derived image, immutable tags, scan on push, lifecycle policy | |
| GitHub OIDC role per derived repository | Trust the exact `repo:<org>/<repo>:ref:refs/heads/main` subject, or the immutable repository-ID subject format; push to its own repository only. |
| Worker key secrets: Secrets Manager to Kubernetes Secret with a precondition on hostname and organisation | Opt-in flag. |

Recommended for a rebuild: a `tenant` module that creates all of the above from one map entry, so a
new project is one block in a tfvars file and one apply of a tenant-scoped state. The rebuild layout
in `examples/terraform/repo-layout.md` gives each tenant its own stack under
`envs/<env>/tenants/<tenant>/`, reading the `core` and `platform` stacks through remote state, so a
tenant plan never touches shared resources.

## Step 4: GitOps additions (Flux)

| Addition | Notes |
|---|---|
| `apps/base/<app>-<proj>/` and `apps/<env>/<app>-<proj>/` | Copy the closest existing instance. Pin the image by digest. Set `ACCESS_CONTROL_ALLOW_ANONYMOUS_PUBLIC` deliberately. |
| A separate `Kustomization` for the tenant | So its health does not block the shared apps. |
| `workflows/<env>/templates/<proj>-*.yaml` | One `WorkflowTemplate` per worker or pipeline. Own service account, role and binding per worker type. Override `archiveLogs` deliberately. |
| Queue work | Do **not** add a per-minute `CronWorkflow`. Run a long-lived poller or submit on demand. See [../30-processing/compute-placement.md](../30-processing/compute-placement.md). |
| A manifest-check CI job | Render all overlays, enforce digest images, no literal secrets, resource bounds, suspend state. |
| README and `AGENTS.md` naming the deploy branch | |

## Step 5: release flow

1. Pull request to the fork; CI (lint, types, tests, build) with no cloud identity.
2. Merge to protected `main`.
3. `workflow_dispatch` publisher reuses CI at the same SHA, builds `linux/amd64` from a pinned base,
   labels source and commit, assumes the project OIDC role, pushes an immutable tag
   `<sha>-<run>-<attempt>`, reads the digest back, saves a receipt.
4. One Flux pull request pins the digest with writer flags off, enables flags with queues
   suspended, and unsuspends after verification, **as one reviewed change with a checklist**, not
   five pull requests.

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
- [ ] Flux overlay added under its own `Kustomization`, image pinned by digest.
- [ ] Workspace admin with 2FA named; catalogue API key and worker keys issued and stored.
- [ ] Manifest-check CI in the GitOps repository.
- [ ] Feature flags default off; migrations additive; brand as configuration.
- [ ] Queue work runs as a poller or on demand, not as a per-minute cron.
- [ ] Upstream sync cadence agreed; generic fixes upstreamed.

## Related

- [shared-infra-change-management.md](shared-infra-change-management.md)
- [secrets-and-identity.md](secrets-and-identity.md)
- [../10-components/infrastructure-terraform.md](../10-components/infrastructure-terraform.md)
- [../10-components/cluster-flux-argo.md](../10-components/cluster-flux-argo.md)
- [../40-app-customisation/customising-the-interface.md](../40-app-customisation/customising-the-interface.md)
- [../60-playbooks/playbook-new-project-deployment.md](../60-playbooks/playbook-new-project-deployment.md)
