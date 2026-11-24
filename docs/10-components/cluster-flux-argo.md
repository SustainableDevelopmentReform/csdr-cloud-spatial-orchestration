# Cluster GitOps: Flux and Argo

**Purpose.** Specify the private GitOps repository (`csdr-cloud-spatial-flux`) that declares
everything running on the Kubernetes cluster: controllers, cluster configuration, monitoring, Argo
Workflows and Argo Events, the web-app instances and the Argo `WorkflowTemplate`s that run the
toolkit. The level of detail is enough to rebuild an equivalent repository.
**Read this when** you build a Flux repository for a new deployment, change what runs on the
cluster, debug a reconciliation, or operate the reference deployment.

Facts about the reference deployment were checked in 2026-11 against the private Flux repository
and the running cluster (read-only); statements marked "checked 2026-11-24" were re-checked after a
derived project's deployment uplift. Inferences are marked as such. What *should* run on the
cluster at all is decided in [compute-placement.md](../30-processing/compute-placement.md); this
document covers how things that belong there are declared.

## Contents

- [What the repository is](#what-the-repository-is)
- [Layout](#layout)
- [Reconciliation chain](#reconciliation-chain)
- [Bootstrap](#bootstrap)
- [Infrastructure controllers](#infrastructure-controllers)
- [Infrastructure configs](#infrastructure-configs)
- [Monitoring](#monitoring)
- [Argo Workflows](#argo-workflows)
- [Argo Events](#argo-events)
- [Web-app instances](#web-app-instances)
- [One-off manifests](#one-off-manifests)
- [What Flux expects Terraform to have created](#what-flux-expects-terraform-to-have-created)
- [Multi-tenant lessons](#multi-tenant-lessons)
- [Operations runbook](#operations-runbook)
- [Known issues in the reference deployment (checked 2026-11)](#known-issues-in-the-reference-deployment-checked-2026-11)

## What the repository is

A Flux v2 repository for one EKS cluster. Flux runs in the cluster, pulls one branch of the
repository over SSH, and applies it with Kustomize and Helm. Nobody runs `kubectl apply` for
anything declared in it.

| Owns | Does not own (Terraform does) |
|---|---|
| cert-manager, ingress-nginx, the database TCP proxy, Flux notifications | The EKS cluster, Fargate profiles for system pods, node IAM |
| ClusterIssuers, the default StorageClass | Karpenter (Helm release, NodePools, EC2NodeClass) |
| Monitoring: kube-prometheus-stack, Loki, Alloy, dashboards | external-dns, the EBS CSI driver |
| Argo Workflows, Argo Events, their RBAC and EventBus | RDS Postgres, S3 buckets, ECR repositories |
| Web-app Deployments, Services, Ingresses | IRSA roles and the ServiceAccounts that carry them |
| `WorkflowTemplate`s and `CronWorkflow`s | Every Kubernetes Secret the manifests reference, and the `db-endpoint` Service |

**Why it is private.** It contains no secret values (those live in Terraform-created Kubernetes
Secrets), but it does contain environment-specific registry paths, hostnames, bucket names, entity
UUIDs, tenant overlays and the shape of the access model. This guide describes it with placeholders
instead. The public, generic equivalents are in [examples/flux/](../../examples/flux/README.md) and
[examples/argo/](../../examples/argo/README.md).

## Layout

The full tree with a purpose for every entry is in
[examples/flux/repo-layout.md](../../examples/flux/repo-layout.md). In short:

```text
clusters/<env>/{flux-system/, infrastructure.yaml, apps.yaml, workflows.yaml}
infrastructure/{controllers/, configs/}
apps/{base,<env>}/{argo/, <app-instance>/, monitoring/}
workflows/{base,<env>}/{templates/, cron/, once/}
tenants/<tenant>/{app/{base,<env>,migrate}/, workers/}     # one per derived project
```

The reference has one environment directory (`dev`) for one cluster. "Production" is a second
web-app instance in its own namespace on the same cluster, behind the same Flux path. If you need
separate clusters, add `clusters/<env>/`, `apps/<env>/` and `workflows/<env>/` per cluster and
bootstrap each cluster against its own `clusters/<env>` path.

## Reconciliation chain

```mermaid
flowchart LR
    TF[("Terraform<br/>cluster, Karpenter, external-dns,<br/>EBS CSI, IRSA, RDS, Secrets")]
    GR["GitRepository flux-system<br/>one deploy branch, every 1m"]
    ROOT["Kustomization flux-system<br/>./clusters/env, every 10m"]
    IC["infra-controllers<br/>./infrastructure/controllers"]
    CFG["infra-configs<br/>./infrastructure/configs"]
    APPS["apps<br/>./apps/env"]
    WF["workflows<br/>./workflows/env"]
    TF -. must exist first .-> GR
    GR --> ROOT
    ROOT --> IC
    IC -- dependsOn --> CFG
    CFG -- dependsOn --> APPS
    CFG -- dependsOn --> WF
    APPS -. installs Argo CRDs used by .-> WF
```

| Kustomization | Path | Interval | Retry | dependsOn | prune | wait | timeout |
|---|---|---|---|---|---|---|---|
| `flux-system` (root) | `./clusters/<env>` | 10m | - | - | true | - | - |
| `infra-controllers` | `./infrastructure/controllers` | 1h | 1m | - | true | true | 5m |
| `infra-configs` | `./infrastructure/configs` | 1h | 1m | `infra-controllers` | true | true | 5m |
| `apps` | `./apps/<env>` | 10m | - | `infra-configs` | true | true | 5m |
| `workflows` | `./workflows/<env>` | 10m | - | `infra-configs` | true | true | 5m |
| `<tenant>-app-migrate` | `./tenants/<tenant>/app/migrate` | 10m | - | `infra-configs` | true | true | 10m |
| `<tenant>-app` | `./tenants/<tenant>/app/<env>` | 10m | - | `<tenant>-app-migrate` | true | true | 5m |
| `<tenant>-workers` | `./tenants/<tenant>/workers` | 10m | - | `<tenant>-app` | true | true | 5m |

The three tenant rows are one chain per derived project (checked 2026-11-24); generic manifest:
[tenant-kustomizations.yaml](../../examples/flux/tenant-kustomizations.yaml).

The `GitRepository` polls every minute, so a merged change normally lands within a minute for the
root, and within the child's interval otherwise. Use `flux reconcile` to apply sooner.

Notes for a rebuild:

- `wait: true` makes a Kustomization `Ready` only when every object it applied is healthy. One
  broken Deployment in `apps` therefore holds the whole `apps` Kustomization not ready. This is the
  main reason to give tenants their own Kustomization (see [Multi-tenant lessons](#multi-tenant-lessons)).
- `workflows` depends only on `infra-configs`, but the Argo CRDs come from the HelmRelease in
  `apps`. On a fresh cluster the first `workflows` apply fails until Argo is installed, then
  succeeds on retry. Add `apps` to its `dependsOn` if you prefer an ordered first install.
- The reference mixes Flux API versions (`kustomize.toolkit.fluxcd.io/v1beta2` next to `v1`,
  `helm.toolkit.fluxcd.io/v2beta1` next to `v2`). Use the current stable versions everywhere:
  `source.toolkit.fluxcd.io/v1`, `kustomize.toolkit.fluxcd.io/v1`, `helm.toolkit.fluxcd.io/v2`,
  `notification.toolkit.fluxcd.io/v1beta3`.
- `apps/<env>/` had no `kustomization.yaml` in the reference, so Flux generated one that included
  every subdirectory and a new directory deployed without any other file changing. Write an explicit
  `apps/<env>/kustomization.yaml` so additions are visible in review. The reference now has one
  (checked 2026-11-24); adding it changed nothing on the cluster because it listed exactly the
  directories already deployed. Verify that by comparing the Kustomization's inventory with the
  render before merging.
- `workflows/<env>/kustomization.yaml` lists `templates` and `cron` explicitly. `once/` is never
  listed.

Generic manifests: [clusters-kustomizations.yaml](../../examples/flux/clusters-kustomizations.yaml),
[gotk-sync.example.yaml](../../examples/flux/gotk-sync.example.yaml).

## Bootstrap

Prerequisites: Terraform has applied (cluster, Karpenter, IRSA, Secrets; see
[What Flux expects Terraform to have created](#what-flux-expects-terraform-to-have-created)), and
your kubeconfig points at the cluster.

1. Choose **one** deploy branch. The cluster tracks only that branch. Do not imply a promotion flow
   between branches that does not exist.
2. Write the branch name and the bootstrap command in the Flux repository's `README.md`, and keep
   it current. In the reference deployment the README said `main` while the cluster tracked a
   different branch, and `main` was still at its initial commit: anyone following the README would
   have merged to a branch that never deploys. The README now names the deploy branch and the
   bootstrap command (checked 2026-11-24).
3. Bootstrap with a GitHub token that can add deploy keys to the repository:

   ```sh
   export GITHUB_TOKEN=<token>
   flux bootstrap github \
     --owner=<org> \
     --repository=<flux-repo> \
     --branch=<deploy-branch> \
     --path=clusters/<env>
   ```

   This installs the Flux controllers, creates an SSH deploy key (read-only by default; add
   `--read-write-key` only if you will use Flux image automation to push commits), and commits
   `clusters/<env>/flux-system/{gotk-components.yaml,gotk-sync.yaml,kustomization.yaml}`.
4. Add `clusters/<env>/{infrastructure,apps,workflows}.yaml` and push to the deploy branch.
5. Watch: `flux get kustomizations --watch`. Expect `workflows` to fail once on a fresh cluster
   (see above).

To change the branch later, re-run bootstrap with the new `--branch`; do not hand-edit
`gotk-sync.yaml`.

## Infrastructure controllers

`infrastructure/controllers/` holds everything that installs CRDs or long-lived controllers.

| Component | How | Reference (2026-11) | Rebuild guidance |
|---|---|---|---|
| cert-manager | Namespace, `HelmRepository` (`https://charts.jetstack.io`), `HelmRelease` | Chart `1.19.x` (v1.19.6 running), CRDs installed by the chart, install remediation 3 retries | Pin the minor (`1.19.x`). Upgrade **one minor at a time**: back up first (`kubectl get --all-namespaces -o json issuer,clusterissuer,cert > backup.json`), read the upgrade notes for that minor, then test by creating a staging Certificate through an Ingress. Newer charts replace `installCRDs: true` with `crds.enabled: true`. |
| ingress-nginx | Namespace, `HelmRepository` (`https://kubernetes.github.io/ingress-nginx`), `HelmRelease` | Service type `LoadBalancer`; chart was unpinned (`"*"`), now pinned to the installed `4.15.1` (checked 2026-11-24) | Pin the chart version and upgrade deliberately. Keep snippet annotations disabled (the chart default) unless you need them: they let anyone who can create an Ingress inject NGINX configuration. The upstream ingress-nginx project announced its retirement (best-effort maintenance ending March 2026); for a new build, evaluate a maintained ingress or Gateway API controller and check upstream status first. |
| db-proxy | `Deployment pg-proxy` in namespace `db`, image `tecnativa/tcp-proxy`, 1 replica | Listens on `:5432`, forwards to `db-endpoint.db.svc.cluster.local:5432` with 1-day timeouts | This is a **plain TCP relay** for operators (`kubectl port-forward -n db deploy/pg-proxy 5432:5432`), so the database needs no public endpoint. It does **no connection pooling**; workloads connect to `db-endpoint` directly. If you need pooling, add PgBouncer or RDS Proxy as a separate decision. |
| Flux notifications | `Provider` (type `slack`) in `flux-system`, webhook URL from Secret `slack-webhook` | Provider plus the `Alert` below (checked 2026-11-24). Until then there was no `Alert`, so nothing was ever sent. | Add an `Alert` (below). Delete stale sources first: the new `Alert` reports every `Ready=False` object, including forgotten test `GitRepository`s. |

Minimum useful `Alert`:

```yaml
apiVersion: notification.toolkit.fluxcd.io/v1beta3
kind: Alert
metadata:
  name: flux-errors
  namespace: flux-system
spec:
  providerRef:
    name: slack
  eventSeverity: error
  eventSources:
    - kind: GitRepository
      name: "*"
    - kind: Kustomization
      name: "*"
    - kind: HelmRelease
      name: "*"
      namespace: argo
    - kind: HelmRelease
      name: "*"
      namespace: monitoring
    - kind: HelmRelease
      name: "*"
      namespace: cert-manager
    - kind: HelmRelease
      name: "*"
      namespace: ingress-nginx
```

## Infrastructure configs

`infrastructure/configs/` holds objects that need the controllers' CRDs.

| Object | Reference | Rebuild guidance |
|---|---|---|
| `ClusterIssuer letsencrypt-staging` | ACME staging, HTTP-01 solver through ingress class `nginx` | Use for testing new hostnames; staging certificates are not browser-trusted. |
| `ClusterIssuer letsencrypt-production` | ACME production, HTTP-01 through `nginx` | Referenced by every Ingress via `cert-manager.io/cluster-issuer`. The ACME `email` is a role mailbox, not a person. HTTP-01 needs the hostname to resolve to the load balancer first (external-dns does that from the Ingress annotation). |
| `StorageClass gp3` (default) | `provisioner: kubernetes.io/aws-ebs` (legacy in-tree name) although the EBS CSI driver is installed | Use `provisioner: ebs.csi.aws.com`, `volumeBindingMode: WaitForFirstConsumer`, `allowVolumeExpansion: true`, `parameters: {type: gp3, fsType: ext4}`. The provisioner field is immutable: delete and recreate the StorageClass to change it (existing volumes are unaffected). |

## Monitoring

Declared in `apps/base/monitoring/` with environment patches in `apps/<env>/monitoring/`, all in
namespace `monitoring`.

| Component | Reference (2026-11) | Notes |
|---|---|---|
| kube-prometheus-stack | Chart `78.x` (78.5.0). Alertmanager disabled. Prometheus retention 24h. PodMonitor selector `app.kubernetes.io/component: monitoring` in all namespaces. node-exporter excluded from Fargate nodes with a node affinity on `eks.amazonaws.com/compute-type NotIn [fargate]`. | The env patch adds Grafana admin credentials and OIDC login from the Terraform-created Secret `grafana-config` (via `valuesFrom`), a Grafana Ingress with cert-manager TLS, and a Loki datasource. Grafana roles map from identity-provider groups (`grafana-admin`, `grafana-editor`). |
| Loki | Chart `6.45.x`. Single-binary mode, TSDB schema v13, chunks and ruler in S3, 12h retention, ServiceAccount `loki` (Terraform-created, IRSA to the Loki buckets). | Set `singleBinary.replicas` explicitly to 1; the reference values say 0 while a pod runs. |
| Grafana Alloy | Chart `1.4.x`, DaemonSet discovering pods and pushing logs to `loki-gateway`. | DaemonSets do not run on Fargate; system pods on Fargate are therefore not in Loki. |
| Dashboards | Flux control-plane, cluster and log dashboards as JSON, generated into a ConfigMap labelled `grafana_dashboard: "1"` by a Kustomize `configMapGenerator`; Grafana's sidecar loads them. | Remove template leftovers (the reference carries an unrelated example dashboard). |
| Flux metrics | A `PodMonitor` that scrapes the Flux controllers, labelled to match the selector above. | Needed for the Flux dashboard. |

Short retention (24h metrics, 12h logs) keeps cost down but means a weekend incident is gone by
Monday. The Argo log archive (below) is the long-term record for workflow pods.

## Argo Workflows

### Installation

`apps/base/argo/` holds a `HelmRepository` (`https://argoproj.github.io/argo-helm`) and a
`HelmRelease argo-workflows`; `apps/<env>/argo/` patches it. Reference: chart `0.46.1`, controller
v3.7.4. Generic version: [argo-helmrelease.example.yaml](../../examples/flux/argo-helmrelease.example.yaml).

| Setting | Value | Why |
|---|---|---|
| `singleNamespace: true` | Controller and server watch only `argo` | Smallest RBAC footprint. A multi-tenant cluster needs more namespaces (see below). |
| `workflow.serviceAccount.create: false`, `name: argo-workflow-sa` | ServiceAccount from Terraform with an IRSA role | Workflow pods get S3 access through IRSA. No AWS keys in templates. |
| `workflow.rbac.create: true` | Executor Role for that ServiceAccount | Lets the wait container write `workflowtaskresults`. |
| `valuesFrom: Secret argo-values (key values.yaml)` | Terraform-rendered SSO and artifact-repository values | Keeps issuer URLs, client ids and bucket names out of git. |
| `server.extraArgs: [--auth-mode=sso]` | SSO through the cluster's OIDC provider | |
| `server.ingress` | nginx, `cert-manager.io/cluster-issuer: letsencrypt-production`, external-dns hostname, TLS Secret `argo-ingress` | |
| `server.logging.level` | `info` (and glog level `0`) | The reference left `debug` and glog level 9 on after troubleshooting; reset to `info` and `0` (checked 2026-11-24). |
| `controller.persistence.postgresql` | Database `argo` on the shared Postgres via `db-endpoint`, credentials from Secret `argo` (keys `username`, `password`), `ssl: true`, `sslMode: require` | |
| `controller.persistence.archive` | **Set `true`**, with `archiveTTL` (the reference now sets `true` and `180d`, checked 2026-11-24) | Without it, a completed Workflow disappears when its `ttlStrategy` fires (300 s in the reference templates) and the only history is the S3 log archive. `archiveTTL` bounds growth. The chart copies `controller.persistence` into the controller ConfigMap's `persistence` block verbatim; confirm with `kubectl -n argo get cm <release>-workflow-controller-configmap -o jsonpath='{.data.config}'`. |

### SSO RBAC

With `--auth-mode=sso` and `sso.rbac.enabled: true`, the server maps each user to a ServiceAccount
in `argo` by evaluating annotations on ServiceAccounts against the user's token claims, highest
precedence first:

```yaml
apiVersion: v1
kind: ServiceAccount
metadata:
  name: argo-read-write-login
  namespace: argo
  annotations:
    workflows.argoproj.io/rbac-rule: "'argo-users' in groups"   # members of this IdP group
    workflows.argoproj.io/rbac-rule-precedence: "10"
---
apiVersion: v1
kind: ServiceAccount
metadata:
  name: argo-default-login
  namespace: argo
  annotations:
    workflows.argoproj.io/rbac-rule: "true"                     # everyone else who can log in
    workflows.argoproj.io/rbac-rule-precedence: "0"
---
# Kubernetes >= 1.24 no longer creates token Secrets automatically. The Argo server needs one per
# login ServiceAccount.
apiVersion: v1
kind: Secret
metadata:
  name: argo-read-write-login.service-account-token
  namespace: argo
  annotations:
    kubernetes.io/service-account.name: argo-read-write-login
type: kubernetes.io/service-account-token
```

Bind `argo-read-write-login` to an admin Role (CRUD on `workflows`, `workflowtemplates`,
`cronworkflows`, `workflowtaskresults`, `eventsources`, `sensors`, plus `pods`, `pods/log`,
`events`) and `argo-default-login` to a read-only Role (get/list/watch on the same Argo resources
and on `pods/log`, `events`). Give SSO Roles only what they need; in particular do not grant
`secrets` in a namespace that holds API keys or database credentials. Also bind a minimal
`executor` Role (create/patch `workflowtaskresults`) to the `default` ServiceAccount so ad hoc
workflows that do not name a ServiceAccount can still report results.

The group claim name depends on the identity provider (for AWS Cognito it is `cognito:groups`; set
`sso.customGroupClaimName`).

### Logs and the artifact repository

- The controller's default artifact repository has `archiveLogs: true`: every pod's `main.log` is
  uploaded to an S3 bucket when the pod ends. In the reference this produced about 172,000 log
  objects over 15 months and is the only long-term record of what ran.
- No public template uses Argo input/output artifacts. Data moves through S3 URLs passed as
  parameters; only logs go to the artifact repository.
- Use IRSA for the artifact bucket rather than static access keys: set `useStaticCredentials: false`
  in the chart values and `useSDKCreds: true` in the S3 repository, and give the IRSA role on the
  workflow ServiceAccount write access to the log bucket (the pod's wait container does the upload).
- A template or tenant that must **not** archive logs has to opt out deliberately, either per
  template:

  ```yaml
  spec:
    templates:
      - name: main
        archiveLocation:
          archiveLogs: false
  ```

  or per workflow through a named repository in a ConfigMap in the workflow's namespace:

  ```yaml
  apiVersion: v1
  kind: ConfigMap
  metadata:
    name: <proj>-artifact-repositories
    namespace: <workflow-namespace>
  data:
    no-archive: |
      archiveLogs: false
  ---
  # in the WorkflowTemplate
  spec:
    artifactRepositoryRef:
      configMap: <proj>-artifact-repositories
      key: no-archive
  ```

  In a derived project deployment one of several templates forgot the override; its pods mounted
  the default repository's credentials and wrote thousands of logs to the shared bucket.

## Argo Events

Installed in `apps/base/argo/` as `HelmRelease argo-events` (chart `2.4.x`, one controller
replica), with:

- `EventBus` (`nats.native`, 3 replicas, token auth). This is the legacy NATS Streaming bus. For a
  rebuild, use a JetStream `EventBus` if you need one at all.
- ServiceAccount `events-serviceaccount` and Role `workflow-creator` (create/get/list/watch on
  `workflows` and `workflowtemplates`) for Sensors that submit workflows.

**Honest status (checked 2026-11, updated 2026-11-24).** In the reference deployment the
event-driven path is scaffolding. GitHub-push, SNS (S3 upload notification) and generic webhook
EventSources and Sensors exist in the repository but are commented out of the kustomization. The
webhook pair used to be deployed, but its Sensor submitted a placeholder template that did not
exist and the web app never called the webhook, so it was removed from the cluster (checked
2026-11-24). The EventBus remains with no clients. **Every real processing run was started by hand (Argo UI or
`argo submit`) or by a `CronWorkflow`.** Do not describe the system as event-driven. If you want the
app to start processing, have it submit a Workflow from a `WorkflowTemplate` through the Argo Server
API or a working webhook Sensor when work is enqueued; see
[compute-placement.md](../30-processing/compute-placement.md).

## Web-app instances

Each instance of `csdr-cloud-spatial-app` is a base directory `apps/base/<instance>/` plus an
overlay per environment `apps/<env>/<instance>/`. The reference runs a development instance and a
production instance this way on one cluster, sharing one Postgres server with a database each.

Generic manifests: [app-instance/](../../examples/flux/app-instance/) (base) and
[app-instance-overlay/](../../examples/flux/app-instance-overlay/) (overlay).

| Object | Name | Notes |
|---|---|---|
| Namespace | `<instance>-web-app-ns` | Created by Terraform (it writes the Secret into it). |
| ServiceAccount | `<instance>-web-app-sa` | Created by Terraform with IRSA to the report (docs) bucket. |
| Secret | `<instance>-web-app-secret` | Created by Terraform. Keys below. |
| Deployment | `<instance>-web-app` | One container: console on `:3000`, API on `:4000`. |
| Services | `<instance>-web-app-frontend` (:3000), `<instance>-web-app-backend` (:4000) | ClusterIP. |
| Ingress | `<instance>-web-app` | `/api` to backend, `/` to frontend. Annotations: `cert-manager.io/cluster-issuer: letsencrypt-production`, `external-dns.alpha.kubernetes.io/hostname: <app-host>`, `nginx.ingress.kubernetes.io/proxy-body-size: 250m`. |

Environment variables:

| Variable | Source | Set in |
|---|---|---|
| `DATABASE_USER`, `DATABASE_PASSWORD` | Secret keys `db_username`, `db_password` | base |
| `BETTER_AUTH_SECRET` | Secret key `better_auth_secret` | base |
| `SMTP_USERNAME`, `SMTP_PASSWORD` | Secret keys `smtp_user_name`, `smtp_password` | base |
| `S3_BUCKET_NAME`, `AWS_REGION` | Secret keys `docs_bucket`, `docs_bucket_region` | base |
| `DATABASE_HOST` | `db-endpoint.db.svc.cluster.local` | base |
| `DATABASE_PORT`, `DATABASE_SSL_MODE` | `5432`, `require` | base |
| `INTERNAL_FRONTEND_URL`, `INTERNAL_BACKEND_URL` | `http://localhost:3000`, `http://localhost:4000` | base |
| `AUTH_EMAIL_MODE`, `AUTH_REQUIRE_EMAIL_VERIFICATION`, `SMTP_HOST`, `SMTP_PORT` | `smtp`, `true`, SES SMTP endpoint, `587` | base |
| `APP_URL`, `AUTH_BASE_URL`, `TRUSTED_ORIGINS` | `https://<app-host>` | overlay |
| `DATABASE_NAME` | one database per instance | overlay |
| `ACCESS_CONTROL_ALLOW_ANONYMOUS_PUBLIC` | `true` for a public catalogue, `false` for a private one | overlay |
| `PMTILES_ALLOWED_ORIGINS` | comma-separated origins allowed to fetch PMTiles | overlay |
| `EMAIL_SENDER` | sender address on your domain | overlay |

Variable names are defined in `csdr-cloud-spatial-app/apps/server/src/env.ts`; see
[web-app.md](web-app.md) for their meaning and for running migrations, which this Deployment does
not do.

Rules for a rebuild:

1. **Pin images by digest** (Kustomize `images:` with `digest:` in the overlay). The reference base
   uses `:latest` with `imagePullPolicy: Always` and the overlays use version tags; a derived project
   deployment pinned by digest, which is the better practice.
2. **Replicas.** Use at least 2 where a rollout must not drop requests, with `maxSurge: 1,
   maxUnavailable: 0`. A single replica with `maxSurge: 0` returns HTTP 503 during every rollout,
   which in a derived project deployment failed every worker that called the API at that moment.
3. **Probes.** Liveness on `/api/v0/healthcheck`, readiness on `/api/v0/readiness` (it checks the
   database), both on port 4000. The reference has none.
4. **Explicit include.** List each instance directory in `apps/<env>/kustomization.yaml`.
5. **Hardening.** `allowPrivilegeEscalation: false` and `capabilities.drop: [ALL]` on the container.

## One-off manifests

`workflows/<env>/once/` holds Workflows that are submitted by hand and never applied by Flux:
database and user creation for a new app instance or for Argo persistence, test pods, ad hoc checks.

- Generic example: [once/create-app-db.workflow.yaml](../../examples/flux/once/create-app-db.workflow.yaml).
  It reads the admin credentials from Secret `db-admin` and the new role's credentials from another
  Secret, and puts nothing secret on the command line.
- The reference also has a `WorkflowTemplate` that seeds an app database by running the app image's
  seed script (`node seed/index.js` in `/app/backend/seed`).
- **Never commit secrets as parameter defaults** (auth secrets, passwords, API keys). Parameters are
  stored in git, shown in the Argo UI and archived with the workflow. Read them from Secrets.
- Submit with `argo submit -n argo --watch workflows/<env>/once/<file>.yaml -p ...`.

## What Flux expects Terraform to have created

Restated from the Flux side: if any of these is missing, the named consumer fails. The Terraform
side is described in [infrastructure-terraform.md](infrastructure-terraform.md) and
[secrets-and-identity.md](../20-deployment/secrets-and-identity.md).

| Namespace / name | Kind | Keys or target | Consumed by |
|---|---|---|---|
| `flux-system/slack-webhook` | Secret | Slack webhook URL (key `address`) | Flux `Provider slack` |
| `argo/argo-values` | Secret | `values.yaml` | `HelmRelease argo-workflows` (`valuesFrom`) |
| `argo/argo-client-secret` | Secret | OIDC client id and secret | SSO section inside `argo-values` |
| `argo/argo-artifact-read-write` | Secret | S3 access keys | Artifact repository in the reference. Not needed with IRSA. |
| `argo/argo` | Secret | `username`, `password` | Argo persistence (Postgres) |
| `argo/db-admin` | Secret | `username`, `password` | One-off DB creation workflows |
| `argo/csdr-api` | Secret | `csdr-api-hostname`, `csdr-api-key` (from Secrets Manager `<proj>/<env>/argo/csdr-api`, JSON keys `CSDR_API_HOSTNAME`, `CSDR_API_KEY`) | Provenance steps of every `WorkflowTemplate`, mapped to env `CSDR_API_HOSTNAME` and `CSDR_API_KEY` |
| `argo/argo-workflow-sa` | ServiceAccount | IRSA role: read/write data bucket, write log bucket | Every `WorkflowTemplate` |
| `<instance>-web-app-ns` | Namespace | - | Web-app overlay |
| `<instance>-web-app-ns/<instance>-web-app-secret` | Secret | `db_username`, `db_password`, `better_auth_secret`, `smtp_user_name`, `smtp_password`, `docs_bucket`, `docs_bucket_region` | Web-app Deployment |
| `<instance>-web-app-ns/<instance>-web-app-sa` | ServiceAccount | IRSA role: report (docs) bucket | Web-app Deployment |
| `<proj>-<tenant>-workers-ns` | Namespace | - | `<tenant>-workers` Kustomization (tenant queue pollers) |
| `<proj>-<tenant>-workers-ns/<worker-key-secret>` | Secret | the workload key (one key per Secret), copied from Secrets Manager with a precondition on hostname and organisation | Worker Deployments (`secretKeyRef`) |
| `monitoring/grafana-config` | Secret | Grafana admin and OIDC values | kube-prometheus-stack patch (`valuesFrom`) |
| `monitoring/loki` | ServiceAccount | IRSA role: Loki chunk and ruler buckets | Loki HelmRelease |
| `db/db-endpoint` | Service (ExternalName) | the RDS endpoint | db-proxy, web apps, Argo persistence, DB workflows |
| Databases on the Postgres server | - | `argo`, one per app instance | Argo persistence, web apps (create with the one-off workflow) |
| Karpenter NodePools and EC2NodeClass | Karpenter CRs | spot capacity, instance families, disk | Every workload that is not on Fargate |

## Multi-tenant lessons

From a derived project deployment that added a private web-app instance and several queue workers
to the shared repository and cluster (checked 2026-11; items 1, 3, 5, 6 and 7 re-checked
2026-11-24 after that deployment adopted the fixes):

1. **Separate Flux objects per tenant.** The tenant overlay shared the `apps` Kustomization with the
   production instance, so a broken tenant manifest blocked `wait: true` health for the public apps
   and `prune` coupled their lifecycles. Give each tenant its own `Kustomization` with its own
   `dependsOn`, and ideally its own `GitRepository` pointing at a tenant-owned private repository.
   The derived project now runs the chain `<tenant>-app-migrate` -> `<tenant>-app` ->
   `<tenant>-workers` from `tenants/<tenant>/` in the shared repository (checked 2026-11-24); see
   [tenant-kustomizations.yaml](../../examples/flux/tenant-kustomizations.yaml).
2. **A workflow namespace per tenant.** The tenant's templates, ServiceAccounts and Secrets sat in
   the shared `argo` namespace next to the ServiceAccount with write access to the public data
   bucket, under the same SSO roles. Run tenant workflows in their own namespace (Argo
   `managedNamespace`, or a cluster-scoped controller with per-namespace RBAC).
3. **Do not make the scheduler the queue.** Per-minute `CronWorkflow`s that each start a pod to ask
   the app for work produced about 1,900 pods a day, almost all no-ops. The derived project replaced
   them with long-running Deployment pollers in a tenant namespace (`csdr <kind> worker
   --poll-seconds 60`, no IRSA, workload key from a Secret; checked 2026-11-24). Its toolkit has
   since gained SIGTERM-safe shutdown, a heartbeat file for a liveness probe and quiet idle logging;
   the running pollers adopt them with their next image digest. See [worker-deployment.yaml](../../examples/flux/worker-deployment.yaml)
   and [compute-placement.md](../30-processing/compute-placement.md).
4. **Override inherited defaults on purpose.** The controller-wide `archiveLogs: true` applies to
   every tenant unless overridden (see [Logs and the artifact repository](#logs-and-the-artifact-repository)).
5. **Scope CI manifest checks.** Rendering every overlay with `kubectl kustomize` on each pull
   request is cheap and caught real problems. A check that covers only one tenant, on a branch
   without protection, is advisory. Run it for the whole repository and make it required. A check
   that encodes the current shape can also lock in an anti-pattern: the derived project's first
   check *required* its per-minute pollers. Write the contract from the target design; the rules
   are listed in [new-project-deployment.md](../20-deployment/new-project-deployment.md#flux-manifest-check-contract).
6. **Promotion churn.** Promoting by editing an image digest by hand produced dozens of one-line
   commits to one file in a week. Batch promotions into one release pull request, or use Flux image
   automation with a policy. The derived project now names its migrate Job after the image digest
   and rewrites the Deployment and the Job with one release script, so a release is one pull request
   (checked 2026-11-24); see [app-migrate-job.yaml](../../examples/flux/app-migrate-job.yaml).
7. **Ownership handover: render byte-identical objects from both Kustomizations.** When objects move
   from a shared Kustomization to a tenant one, there is a window in which both apply them. Both
   use the same server-side-apply field manager (`kustomize-controller`), so if the two renders
   differ, each reconcile overwrites the other's fields (replicas, probes, rollout strategy) and
   the Deployment rolls every interval. Make the old path render the new overlay (for example its
   `kustomization.yaml` points at `../../../tenants/<tenant>/app/<env>`), annotate the moving
   objects `kustomize.toolkit.fluxcd.io/prune: disabled` so the old Kustomization cannot delete
   them when it lets go, reconcile the new Kustomization last, confirm the objects carry the new
   owner label, and only then remove the old path in a second pull request. Keep object names
   unchanged so the move is a handover, not a delete and recreate (checked 2026-11-24).

## Operations runbook

Connect:

```sh
aws eks update-kubeconfig --region <region> --name <cluster-name>
kubectl config current-context
```

Flux:

```sh
flux get sources git -A                     # what commit each source is at
flux get kustomizations -A                  # Ready / message per Kustomization
flux get helmreleases -A
flux reconcile source git flux-system       # pull now
flux reconcile kustomization workflows --with-source
flux logs --level=error --since=1h
kubectl -n flux-system describe kustomization apps
```

Database (operator access through the TCP relay):

```sh
kubectl port-forward -n db deploy/pg-proxy 5432:5432      # keep running
kubectl -n argo get secret db-admin -o jsonpath='{.data.username}' | base64 -d
kubectl -n argo get secret db-admin -o jsonpath='{.data.password}' | base64 -d
psql -h localhost -p 5432 -U <admin-user> -d <database>
```

Argo (the CLI uses your kubeconfig):

```sh
argo -n argo template list
argo -n argo submit --from workflowtemplate/<template-name> -p overwrite=--overwrite --watch
argo -n argo list --running
argo -n argo get <workflow-name>
argo -n argo logs <workflow-name> --follow
argo -n argo retry <workflow-name>                        # re-run failed nodes only
kubectl -n argo logs <pod-name> -c main
kubectl -n argo port-forward pod/<process-geometry-pod> 8787:8787   # Dask dashboard
```

Workflow history after the Workflow object is gone: the Argo UI's archived workflows (only with
`archive: true`), otherwise the pod logs in the artifact bucket under the workflow name.

Web apps:

```sh
kubectl -n <instance>-web-app-ns rollout status deploy/<instance>-web-app
kubectl -n <instance>-web-app-ns logs deploy/<instance>-web-app --since=1h
```

Find objects on the cluster that Flux does not manage (Flux labels what it applies):

```sh
kubectl -n argo get workflowtemplates,cronworkflows -l '!kustomize.toolkit.fluxcd.io/name'
```

## Known issues in the reference deployment (checked 2026-11)

Generic list. Fix these in a rebuild rather than copying them. Items marked **Resolved** were fixed
in the reference deployment and re-checked read-only against the cluster on 2026-11-24; they stay
here, with the lesson, so a rebuild does not repeat them.

1. **Resolved (checked 2026-11-24).** The ingress-nginx chart version was unpinned (`"*"`), so any
   upstream release was installed on the next reconcile. It is now pinned to the installed version;
   pin to what is running first, then upgrade deliberately.
2. **Resolved (checked 2026-11-24).** Two stale `GitRepository` objects pointed at deleted test
   branches and had been `Ready=False` for about a year. They are deleted. Delete test sources when
   the test ends, and before adding an `Alert`, which would report them.
3. **Resolved (checked 2026-11-24).** Cluster-only `WorkflowTemplate`s: templates left over from
   renames existed on the cluster but not in git. They had been applied by hand, so Flux `prune`
   never removed them, and they still appeared in the Argo UI. They are deleted, and the label query
   in the [Operations runbook](#operations-runbook) now returns nothing. Rule: if it is not in git,
   delete it.
4. **Resolved (checked 2026-11-24).** The Argo server ran with `debug` logging and glog level 9,
   left on after troubleshooting. Now `info` and `0`.
5. **Resolved (checked 2026-11-24).** A Flux Slack `Provider` existed but no `Alert`, so failed
   reconciliations notified nobody. An `Alert` at error severity now covers every `GitRepository`
   and `Kustomization` and the `HelmRelease`s in the platform namespaces (shape above).
6. Known issue: the default `gp3` StorageClass uses the legacy in-tree provisioner name
   `kubernetes.io/aws-ebs` although the EBS CSI driver is installed.
7. Known issue: the web-app base and every public `WorkflowTemplate` default to image tag `latest`
   with `imagePullPolicy: Always`. Runs are not reproducible from the template alone, and every
   workflow pod pulls a ~0.85 GB image. (The derived project's tenant manifests pin by digest and a
   manifest check refuses `:latest` there; the public templates are unchanged, checked 2026-11-24.)
8. **Resolved (checked 2026-11-24).** No workflow archive (`persistence.archive` unset) while
   templates delete Workflow objects 300 s after completion. The archive is now on with an
   `archiveTTL`.
9. **Resolved (checked 2026-11-24).** Karpenter nodes reported a ~19 GiB root disk (about 16.6 GB
   allocatable ephemeral storage) although the EC2NodeClass mapped a 120 GiB gp3 volume to
   `/dev/xvda`. Confirmed cause: the node AMI's root device is `/dev/sda1`, so the mapping never
   applied to the root volume. Mapping `/dev/sda1` with `rootVolume: true` gives new nodes about
   110 GB allocatable ephemeral storage; existing nodes keep the small disk until Karpenter drift
   replaces them. The small disk explained the DiskPressure and ephemeral-storage evictions seen in
   both product runs and short-lived worker pods. See
   [infrastructure-terraform.md section 9](infrastructure-terraform.md#9-design-weaknesses-to-fix-in-a-rebuild).
10. Known issue: `process-geometry` is over-fragmented: about 135,000 pods across the public product
    runs, with most doing under 30 s of work. See
    [workflow-templates.md](../30-processing/workflow-templates.md#recommended-improvements-for-a-rebuild).
11. **Resolved (checked 2026-11-24).** The Flux repository README named a different deploy branch
    from the one the cluster tracks. It now names the tracked branch and the bootstrap command.
12. **Resolved (checked 2026-11-24).** `apps/<env>/` had no `kustomization.yaml`, so every
    subdirectory deployed implicitly. It now lists its directories explicitly.
13. Partly resolved: the deployed Argo Events Sensor that submitted a non-existent template has been
    removed with its webhook EventSource (checked 2026-11-24). Known issue: the EventBus remains, with
    no clients, on legacy NATS Streaming; remove it or move to JetStream if you need events.
14. Known issue: mixed Flux API versions (`v1beta2`/`v2beta1` next to `v1`/`v2`). The notification
    objects now use `v1beta3` (checked 2026-11-24); other objects are unchanged.
15. Known issue: Loki values set `singleBinary.replicas: 0` while a Loki pod runs, and an unrelated
    example dashboard from a template is still deployed.
16. Known issue (outside this repository): the GPU NodePool lists an instance type that does not
    exist (`g4.2xlarge`; `g4dn.2xlarge` was probably intended). No processing template requests
    GPUs.
17. **Resolved (checked 2026-11-24).** A derived project's queue workers ran as per-minute
    `CronWorkflow`s in the shared `argo` namespace (about 1,900 pods a day, mostly no-ops, failing on
    cold image pulls and disk evictions). Its source-import queues now run as long-running Deployment
    pollers in a tenant namespace, and their `CronWorkflow`s are suspended pending deletion. One
    remaining queue, whose worker still needs a Deployment execution mode, runs at a 5-minute interim
    schedule. See [Multi-tenant lessons](#multi-tenant-lessons) item 3.

## Related

- [processing-toolkit.md](processing-toolkit.md)
- [web-app.md](web-app.md)
- [infrastructure-terraform.md](infrastructure-terraform.md)
- [../20-deployment/aws-eks.md](../20-deployment/aws-eks.md)
- [../20-deployment/secrets-and-identity.md](../20-deployment/secrets-and-identity.md)
- [../20-deployment/new-project-deployment.md](../20-deployment/new-project-deployment.md)
- [../20-deployment/shared-infra-change-management.md](../20-deployment/shared-infra-change-management.md)
- [../30-processing/compute-placement.md](../30-processing/compute-placement.md)
- [../30-processing/workflow-templates.md](../30-processing/workflow-templates.md)
- [../30-processing/running-a-workflow.md](../30-processing/running-a-workflow.md)
- [../../examples/flux/README.md](../../examples/flux/README.md)
- [../../examples/argo/README.md](../../examples/argo/README.md)
