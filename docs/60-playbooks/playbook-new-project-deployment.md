# Playbook: new project deployment on shared infrastructure

**Outcome.** A project instance with its own hostname, database, buckets, images, identities and
workflows, layered on an existing platform, with its repositories and conventions set on day zero.

Prerequisite: [playbook-bootstrap-workspace.md](playbook-bootstrap-workspace.md), and access to the
shared Terraform and Flux repositories.

1. Work through step 0 of
   [../20-deployment/new-project-deployment.md](../20-deployment/new-project-deployment.md) with the
   project owner and record the answers in the project's `AGENTS.md`.
2. If anything is private, mirror the public repositories into private ones, disable inherited
   publish workflows, protect `main`, add `upstream` as fetch-only (step 1 of that document).
3. Before writing project code: open one Terraform pull request per item in step 3 of that
   document, in project-named files. Follow
   [../20-deployment/shared-infra-change-management.md](../20-deployment/shared-infra-change-management.md)
   for plan, review and apply.
4. Confirm the ECR repositories and OIDC roles exist, then publish the first project images.
5. Open one Flux pull request adding the app overlay under its own `Kustomization`, image pinned by
   digest, flags off. Confirm Flux reconciles and the instance answers on `/api/v0/healthcheck`.
6. Create the project database and user, migrate, seed, name the workspace admin, enable 2FA, issue
   the catalogue API key and any worker keys from service users, store them in Secrets Manager,
   apply the opt-in secret bridge.
7. Configure the project buckets' CORS and public prefix for the project origin only. Never write
   project data to the shared public bucket.
8. Add workflow templates for the project under project-named files. For queue work, deploy a
   long-running Deployment poller under `<tenant>-workers`, not a cron (see
   [worker-deployment.yaml](../../examples/flux/worker-deployment.yaml) and
   [../30-processing/compute-placement.md](../30-processing/compute-placement.md)). The app overlay
   from step 5 and its digest-named migrate Job belong in the same tenant chain,
   `<tenant>-app-migrate` -> `<tenant>-app` -> `<tenant>-workers`
   ([tenant-kustomizations.yaml](../../examples/flux/tenant-kustomizations.yaml)).
9. Add the manifest-check CI job to the Flux repository if it does not cover the new overlay.
10. Run the first workflow, register a run, set main, refresh summary, verify in the console.
11. Report: repositories created, identities created (names only), pull requests opened and applied,
    deviations from the checklist in the deployment document.
