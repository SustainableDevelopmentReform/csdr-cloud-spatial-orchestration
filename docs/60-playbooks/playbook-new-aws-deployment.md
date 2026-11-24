# Playbook: new AWS deployment

**Outcome.** A new environment: Terraform-managed AWS account resources, an EKS cluster reconciled
by Flux, Argo Workflows, an app instance reachable over HTTPS, and a first registered run.

Prerequisite: [playbook-bootstrap-workspace.md](playbook-bootstrap-workspace.md). This playbook
creates billable resources and needs explicit authorisation for the account and budget.

1. Read [../20-deployment/deployment-tiers.md](../20-deployment/deployment-tiers.md) and confirm
   the Kubernetes tier is the right choice. If not, use
   [../20-deployment/single-vm.md](../20-deployment/single-vm.md) instead.
2. Read the specs: [../10-components/infrastructure-terraform.md](../10-components/infrastructure-terraform.md)
   and [../10-components/cluster-flux-argo.md](../10-components/cluster-flux-argo.md).
3. Create two private repositories: the Terraform repository from
   `examples/terraform/repo-layout.md`, and the Flux repository from `examples/flux/repo-layout.md`.
   Add an `AGENTS.md` to each naming the deploy branch and the apply procedure.
4. Follow [../20-deployment/aws-eks.md](../20-deployment/aws-eks.md) step by step. After each
   apply, run its verification commands before continuing.
5. Pre-create the Secrets Manager secrets listed in `examples/terraform/secrets-manager-prereqs.md`.
   The catalogue API key cannot exist until the app is up; create the secret with a placeholder
   and update it in step 8.
6. Bootstrap Flux, confirm all Kustomizations and HelmReleases are `Ready`.
7. Publish the toolkit and app images to your ECR via the CI OIDC roles. Pin the app overlay to the
   version tag and the workflow templates to a tag or digest.
8. Create the app database and user, run migrations, seed, enable 2FA on the super admin, create the
   API key, store it in the secret, re-apply so it reaches the `argo` namespace.
9. Configure the data bucket per
   [../20-deployment/connecting-the-app-to-data.md](../20-deployment/connecting-the-app-to-data.md)
   and set `PMTILES_ALLOWED_ORIGINS` and `TRUSTED_ORIGINS` on the app overlay.
10. Run the first geometry template from `examples/argo/` against a Geometries entry you created
    in the console. Verify the run, set it as main.
11. Enable cost controls: Karpenter consolidation, pinned images with `IfNotPresent`, workflow
    archive on, no per-minute cron pollers.
12. Report: what was created, the deploy branch, where secrets live (names only), outstanding
    manual steps.
