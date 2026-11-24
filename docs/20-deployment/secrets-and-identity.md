# Secrets and identity

**Purpose.** List every identity and secret in a deployment, who holds it, how it is issued and how
it must not be handled.
**Read this when** you are wiring a new environment, adding a worker, onboarding CI for a new
repository, or reviewing a change that touches credentials.

## Principles

1. **No static cloud keys where a role will do.** Pods use IRSA, CI uses GitHub OIDC, VMs use
   instance roles.
2. **Unattended workers use workload keys, not people's keys.** A person's API key expires with
   them and carries their privileges. Issue a separate key for each worker from a dedicated
   service user, scoped to one organisation.
3. **Secrets never enter git.** Not as parameter defaults in workflow templates, not as comments,
   not in notes files. Pre-commit secret scanning is cheap; use it in every repository including
   private ones.
4. **Terraform seeds Kubernetes Secrets; Flux consumes them by name.** The names are the contract.
   Secrets Manager names follow `<proj>/<env>/<component>/<name>`; the full list with JSON shapes
   is in `examples/terraform/secrets-manager-prereqs.md`. See
   [../10-components/infrastructure-terraform.md](../10-components/infrastructure-terraform.md).
5. **Production writes require two-factor authentication on the key owner.** The app enforces
   this when `NODE_ENV=production`, which is baked into the published image, so it applies to
   every containerised instance including ones you call "dev".

## Inventory

| Identity or secret | Holder | Issued by | Used for | Rotation |
|---|---|---|---|---|
| AWS SSO or CLI profile | Operators | AWS IAM Identity Center | Terraform applies, `kubectl`, `aws` CLI | Session-based |
| EKS cluster admin access entry | Operator role | Terraform (core stack) | Cluster administration | With the role |
| IRSA role for workflows (`argo-workflow-sa`) | Argo workflow pods | Terraform (`service_account` module) | Read/write the data bucket | None (role) |
| IRSA role per app instance | App pods | Terraform (`web_app` module) | Report PDF bucket | None (role) |
| IRSA roles for Loki, Karpenter, external-dns, EBS CSI | Platform pods | Terraform | Platform | None |
| GitHub OIDC role per repository | GitHub Actions | Terraform (`ecr` module) | Push images to that repository's ECR repo only | None; trust is by repository and branch |
| Flux deploy key | Flux source-controller | `flux bootstrap` | Read the GitOps repo over SSH | Re-bootstrap |
| Database master credentials | Secrets Manager; copied to the `argo` namespace as `db-admin` | Terraform (`rds` module) | One-off DB and user creation workflows | Rotate in RDS, re-apply |
| Per-instance DB user and password | `<instance>-web-app-secret` in the app namespace | Terraform (`web_app` module) | App database connection | Rotate in Postgres, update secret, restart |
| `BETTER_AUTH_SECRET` | Same secret | Terraform | Session signing | Rotating logs everyone out |
| SMTP credentials | Same secret | Terraform (`email` module, SES) | Auth emails | Rotate IAM access key |
| Catalogue API key for workflows (Secrets Manager `<proj>/<env>/argo/csdr-api`, Kubernetes Secret `argo/csdr-api`) | Secrets Manager, copied to the `argo` namespace | A human creates the key in the console, stores it in Secrets Manager before apply | Provenance steps posting runs and outputs | Create new key, update secret, re-apply, delete old key |
| Workload keys for queue workers | Secrets Manager, copied to the worker's namespace | A workspace admin issues it for a service user | Claiming and completing queued items via the API | **Expires** (a derived app defaults to 30 days, maximum 90; checked 2026-11-24). See [Workload key expiry and rotation](#workload-key-expiry-and-rotation); revoke on compromise |
| Argo and Grafana SSO | Cognito user pool, clients and groups | Terraform (`auth`, `argo`, `monitoring` modules) | Operator login to Argo UI and Grafana | Cognito |
| Argo artifact bucket credentials | `argo-artifact-read-write` secret | Terraform (`argo` module) | Controller log archiving | Static key today; recommend replacing with IRSA |
| Slack webhook | Secrets Manager `<proj>/<env>/flux/slack-webhook`, Kubernetes Secret `flux-system/slack-webhook` | Pre-created in Secrets Manager | Flux notifications | Rotate in Slack |
| Downstream app API key (optional) | The downstream app's server-side config | A user of the deployment | Server-side reads of non-public resources | Owner-managed |

## Bootstrapping the first administrator in production

The app has no production bootstrap command; the documented path is the seed script, which also
creates an organisation (`csdr` by default, named "Spatial Data Framework"), a super admin user with
two-factor authentication **off**, and a small sample dataset, boundary set and product (checked
2026-11, `csdr-cloud-spatial-app@580f2c2`). Use it once, then clean up:

1. Run migrations, then the seed, with `INITIAL_USER_EMAIL`, `INITIAL_USER_NAME` and a strong
   one-time `INITIAL_USER_PASSWORD` set only for that process. The seed skips entirely if the
   organisation already exists, so it is safe to run once and only once.
2. Sign in as that user, change the password, enable two-factor authentication. Production writes
   are refused until 2FA is on.
3. Delete the sample product, dataset and boundary set in the console, or keep them private.
4. Create the real organisation(s) and invite the real administrators. Keep the seeded super admin
   as a break-glass account with 2FA, or disable it once another super admin exists.
5. Rotate `INITIAL_USER_PASSWORD` out of every environment file; it is not needed again.

A dedicated production bootstrap (no sample data, 2FA enforced at creation) is a known gap in the
upstream app and a good first contribution.

## Creating the catalogue API key correctly

1. Sign in as a user who is `org_admin` or `super_admin` of the organisation that owns the
   datasets, geometries and products the workflows will register against.
2. Enable two-factor authentication on that user.
3. Open `/console/me/api-keys` and create a key with no expiry (or a long one you will track):
   **clear the expiry field** before saving. The public app's form leaves expiry empty by default
   (checked 2026-11, `csdr-cloud-spatial-app@580f2c2`), but a fork may pre-fill it: one derived
   app's form asks for days and defaults to 30 (checked 2026-11-24), so accepting the default
   silently gives the workflows' key a 30-day life.
4. If the user belongs to several organisations, note the organisation ID; workers must send
   `x-sdf-active-organization-id` or the server falls back to the persisted or first membership.
5. Store the key and the API hostname in the secret the workflows read. In the rebuild layout
   that is the Secrets Manager secret `<proj>/<env>/argo/csdr-api` (JSON with the hostname and
   the key; shapes in `examples/terraform/secrets-manager-prereqs.md`), which Terraform copies into
   the `argo` namespace as the Kubernetes Secret `csdr-api`. Workflow steps read it with
   `secretKeyRef`.
6. Never paste the key into a notes file, a prompt file, a template default or a commit message.

For unattended workers, do the same from a dedicated service user, one per worker type, so a
compromised worker key can be revoked without touching people's access.

## Workload key expiry and rotation

A derived app issues workload keys (keys scoped to one organisation and to the worker claim and
report routes, with no user session) only to an organisation admin with 2FA, with a default expiry
of 30 days and a maximum of 90, and a quota of 600 requests per hour per key (checked 2026-11-24).
Unlike the catalogue key, a workload key **will** expire. Record the expiry next to the key (for
example an `expiresAt` field in the Secrets Manager JSON) and schedule the rotation.

Rotate before expiry, without a gap:

1. Issue a new key for the same service user and organisation in the console. Keep the old one.
2. Update the value in the Secrets Manager secret the worker namespace is seeded from. Keep the
   secret name and JSON keys unchanged; they are the contract.
3. Copy it into the cluster with a targeted Terraform apply of the tenant (plan first and confirm
   only the worker Secret changes):
   `terraform plan -target='module.tenant["<tenant>"]' -out=rotate.tfplan`, then
   `terraform apply rotate.tfplan`.
4. Restart the pollers. Environment variables from `secretKeyRef` are read only when a container
   starts:
   `kubectl -n <proj>-<tenant>-workers-ns rollout restart deploy -l app.kubernetes.io/part-of=<tenant>-workers`.
5. Verify: each worker logs its idle-poll line (not 401 or 403), and one queued item completes.
6. Revoke the old key in the console.

A worker that receives 401, 403 or 404 for its key exits rather than retrying, so an expired key
shows up as a crash-looping worker Deployment, not as silently stuck work. Recommended: issue one
key per worker Deployment, so each has its own rate budget and can be rotated or revoked alone.

## Failure modes seen in practice

- A personal operator key used by an automated worker, close to its expiry, discovered late.
- A long-lived key created with a fork's pre-filled 30-day expiry because nobody cleared the field,
  and workload keys issued with their default expiry and no rotation date recorded.
- An auth secret committed as a workflow parameter default.
- An event bus token committed in a manifest, including in a comment.
- A compromised API key copied into a working-notes file that a secret scanner was configured to
  skip.
- An admin role for the Argo UI that can read every secret in the workflow namespace, including
  worker keys and database credentials.

Each of these is prevented by the principles above: secret scanning on every repository, workload
keys, a dedicated workflow namespace per tenant, and least-privilege UI roles.

## Related

- [../10-components/infrastructure-terraform.md](../10-components/infrastructure-terraform.md)
- [../10-components/cluster-flux-argo.md](../10-components/cluster-flux-argo.md)
- [../10-components/web-app.md](../10-components/web-app.md)
- [new-project-deployment.md](new-project-deployment.md)
