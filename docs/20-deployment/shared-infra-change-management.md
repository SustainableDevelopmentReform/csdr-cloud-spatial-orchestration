# Change management for the shared infrastructure repositories

**Purpose.** Set the rules for proposing and applying changes to the shared Terraform and Flux
repositories, so that several projects can share one platform without flooding it with pull
requests or breaking each other.
**Read this when** you are about to open a pull request against the infrastructure or GitOps
repository, or you are setting up a new project that will share them.

## What went wrong before, in numbers

A derived project was deployed onto the shared platform by an agent team over about two weeks in
late 2026. The outcome was functional, but the change pattern was expensive for everyone sharing
the repositories (checked 2026-11):

| Repository | Observation |
|---|---|
| Terraform | About 40 pull requests in 13 days. About 33 were two-to-three-line edits to one JSON file, each adding one object-version pin to an IAM policy. Each needed a manual `terraform apply` of the shared services stack. The policy then hit the IAM size limit and old pins had to be deleted. |
| Flux | About 50 pull requests in 8 days. 73 percent of commits changed four lines or fewer. One Deployment file received 28 image-digest bumps. Each feature went through five pull requests: install suspended, enable the reader with the feature off, enable the feature with its queue suspended, verify rollback, unsuspend the queue. |
| App fork (before it was split out) | 32 of 78 commits were documentation-only "record acceptance" commits. |

None of the Terraform merges deployed anything by themselves, because there is no CI apply. Each
functional merge did imply a manual apply of a stack that carries known drift, so every apply either
touched shared resources or needed `-target`. The Flux merges did deploy immediately, because Flux
reconciles the deploy branch within a minute.

## Rules

### For everyone

1. **One pull request per logical change, not per artefact.** A release of a data package is one
   change even if it touches five pins. A feature rollout is one change with a checklist, not five
   pull requests.
2. **Put release data outside infrastructure code.** Encoding per-release object versions into IAM
   policies makes every data release an infrastructure change. Grant access by versioned prefix and
   verify content hashes in the workflow instead. If you must pin, pin in a tenant-local file with
   its own state and an automated plan.
3. **Keep tenant changes in tenant files.** New files named for the project, opt-in variables that
   default to off, and no edits to shared lists by hand. Shared lists (CORS origins, bucket grants,
   DNS filters) should be computed from a tenant map.
4. **Branch naming:** `<proj>/<topic>` for tenant work, `platform/<topic>` for shared work. Short
   lived. Delete after merge.
5. **Conventional commits**, squash-merge, and never merge `fixup!` or whitespace-only commits.
6. **Evidence goes to a release record, not to git.** Test counts, screenshots, PIDs and acceptance
   notes belong in a private release ledger or the pull request description, not in committed
   documents.
7. **Never commit a secret**, including as a template default or a comment. Run a secret scanner in
   pre-commit on every repository.

### Terraform

1. **Plan before you push.** Attach the plan summary to the pull request. State which resources
   change and confirm they are all yours.
2. **Do not apply unrelated drift.** If the shared stack shows drift you did not cause, say so in
   the pull request and apply with `-target` on your resources only, or fix the drift in its own
   pull request first.
3. **One apply per merged change**, by the person who merged it, recorded in the pull request. If
   you cannot apply, do not merge.
4. **Prefer separate state per tenant.** A tenant stack (`envs/<env>/tenants/<tenant>/` in the
   rebuild layout, see `examples/terraform/repo-layout.md`) that reads the `core` and `platform`
   stacks' outputs via remote state can be planned and applied without touching the platform. This
   is the single biggest reducer of blast radius.
5. **Automate the plan in CI** with a read-only role, so reviewers see the plan without trusting
   the author's paste. Automate the apply only per stack with path filters and a protected branch.
6. **Keep the README current.** The reference repository's README described a directory layout that
   had been renamed a year earlier. Agents follow READMEs literally.

### Flux

1. **Know the deploy branch.** Flux reconciles one branch. Merging to any other branch does
   nothing; merging to the deploy branch deploys within a minute. Write the branch name in the
   README and in `AGENTS.md`.
2. **Separate Kustomizations per tenant.** A failing tenant manifest must not block `wait: true`
   health for the shared apps. Give each tenant its own `Kustomization` (and, ideally, its own
   `GitRepository` pointing at a private tenant repository) with its own `dependsOn`.
3. **Pin images by digest and bump them in one place.** Consider Flux image automation or a daily
   release pull request instead of a pull request per digest.
4. **Use explicit kustomizations**, not directory auto-discovery, so that adding a directory is a
   reviewed include, not an implicit deploy.
5. **Render in CI.** A `kubectl kustomize` render of every overlay plus a contract check (digest
   images, no literal secrets, resource bounds, flag and worker coherence) on every pull request
   catches most mistakes before Flux does. The rule list is in
   [new-project-deployment.md](new-project-deployment.md#flux-manifest-check-contract) (checked
   2026-11-24).
6. **Do not use the scheduler as a queue.** A per-minute `CronWorkflow` to poll for work is a
   change-management problem as well as a cost problem: every suspend and unsuspend is a commit.
   See [../30-processing/compute-placement.md](../30-processing/compute-placement.md).
7. **Clean up after tests.** Stale `GitRepository` objects and hand-applied `WorkflowTemplate`s
   that are not in git accumulate and confuse the next person. If it is not in git, delete it.

## Pull request template

Use this body in both repositories.

```markdown
## What changes
<one paragraph>

## Scope
- Tenant or platform: <proj | platform>
- Files touched are all tenant-scoped: yes/no
- Deploy branch affected (Flux): yes/no

## Plan / render
<terraform plan summary, or `kubectl kustomize` diff summary>

## Apply
- Terraform: applied by <role> on <date> with <-target list or "full">
- Flux: expected reconcile effect

## Rollback
<how to undo>
```

## Related

- [new-project-deployment.md](new-project-deployment.md)
- [../10-components/infrastructure-terraform.md](../10-components/infrastructure-terraform.md)
- [../10-components/cluster-flux-argo.md](../10-components/cluster-flux-argo.md)
- [../60-playbooks/playbook-infra-change.md](../60-playbooks/playbook-infra-change.md)
