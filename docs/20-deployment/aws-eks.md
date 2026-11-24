# Deploy on AWS EKS from zero

**Purpose:** Stand up a complete AWS deployment of the framework (network, EKS, storage, DNS,
SSO, Flux, Argo Workflows, the web app and the processing toolkit) in an empty AWS account.

**Read this when:** you are building a new environment in your own AWS account, rebuilding one,
or tearing one down.

The infrastructure repository this procedure creates is specified in
[../10-components/infrastructure-terraform.md](../10-components/infrastructure-terraform.md). What
Flux installs on the cluster is in
[../10-components/cluster-flux-argo.md](../10-components/cluster-flux-argo.md). This procedure was
written in 2026-11 from the reference deployment's repositories and live inventory; it has not
been executed end to end in a fresh account. Steps that depend on an inference are marked.

## Rules for agents running this procedure

1. Run every `terraform apply` from a saved plan file (`plan -out`, then `apply <file>`). Read the
   plan first.
2. Stop and ask a human if a plan destroys or replaces an RDS instance, an S3 bucket, a hosted
   zone, the EKS cluster or a Cognito user pool, unless you are in [step 18](#18-teardown).
3. Never print secret values into logs or chat. Use `--query` and `jsonpath` to show names only.
4. Use placeholders from `CONTRIBUTING.md` in anything you commit to a public repository.
5. After each step, run its "Check" commands and do not continue until they pass.

## Overview

```mermaid
flowchart TD
  P[1-2 Prerequisites and account] --> R[3-5 Repo, inputs, secrets]
  R --> B[6 bootstrap: state bucket]
  B --> C[7 core: VPC + EKS]
  C --> S[8 platform: Karpenter, DNS, SSO, Argo/monitoring prereqs, RDS, app prereqs]
  S --> V[9 verify cluster]
  V --> I[10 publish images to ECR]
  I --> F[11 flux bootstrap: Argo, cert-manager, ingress, monitoring, apps]
  F --> D[12 create databases]
  D --> M[13 migrate + seed app]
  M --> K[14 2FA + API key into csdr-api]
  K --> W[15 first workflow]
  W --> T[16 DNS, TLS and SSO checks]
```

## What Terraform does not do

Terraform builds the account-level and AWS-side pieces only. It does **not**:

- install Flux (you run `flux bootstrap`, [step 11](#11-hand-over-to-flux));
- install Argo Workflows, Argo Events, cert-manager, ingress-nginx, kube-prometheus-stack, Grafana,
  Loki, Alloy, the web-app Deployments or any WorkflowTemplate (Flux does);
- create the app's databases and roles, run migrations, seed, create app users or API keys
  (steps 12 to 14);
- build or push container images (the toolkit and app repositories' CI does, step 10);
- create the parent Route53 zone, the GitHub Actions OIDC provider, the pre-created Secrets
  Manager secrets, SES production access or Cognito users (steps 2, 5 and 16);
- create the internet-facing load balancer (the ingress controller's `LoadBalancer` Service does),
  EBS volumes for PersistentVolumeClaims (the EBS CSI driver does) or Let's Encrypt certificates
  (cert-manager does). These are invisible to `terraform destroy`.

## 1. Prerequisites

| Need | Detail |
|---|---|
| AWS account | A **dedicated** account per environment (AWS Organizations). Do not share it with unrelated projects. |
| Human access | IAM Identity Center with an administrator permission set, and a CLI profile for it. |
| DNS | A domain `<domain>` with a Route53 **public hosted zone** in this account (or a subdomain of yours delegated to Route53). |
| GitHub | An organisation `<org>`; your copies (forks) of `csdr-cloud-spatial` and `csdr-cloud-spatial-app`; two new **private** repositories for infrastructure and Flux; a token able to create deploy keys on the Flux repository. |
| Tools | `terraform` >= 1.10, `tflint`, `pre-commit`, `aws` CLI v2, `kubectl` (within one minor of the cluster), `helm` 3, `flux` CLI 2.x, `gh`, `jq`, `dig`; optional `argo` CLI. |
| Quotas | EC2 spot vCPU quota for standard instances; G-family spot quota if you will use GPUs; SES production access. |

Check:

```bash
terraform version && tflint --version && pre-commit --version
aws --version && kubectl version --client && helm version --short && flux --version && gh --version
```

## 2. Prepare the AWS account

1. Configure and log in to the CLI profile:

   ```bash
   aws configure sso --profile <profile>
   aws sso login --profile <profile>
   export AWS_PROFILE=<profile> AWS_REGION=<region>
   aws sts get-caller-identity --query Account --output text   # must print <account-id>
   ```

2. Find the administrator role ARN that will get EKS cluster-admin. Use it exactly as returned
   (including its `aws-reserved/sso.amazonaws.com/` path):

   ```bash
   aws iam list-roles --path-prefix /aws-reserved/sso.amazonaws.com/ \
     --query "Roles[?contains(RoleName,'AdministratorAccess')].Arn" --output text
   ```

3. Confirm the parent hosted zone exists and is authoritative:

   ```bash
   aws route53 list-hosted-zones-by-name --dns-name <domain> --query 'HostedZones[0].[Id,Name]'
   dig +short NS <domain>     # must match the zone's NS records
   ```

4. Create the GitHub Actions OIDC provider once per account, if it does not exist. Either add
   this to the `bootstrap` stack:

   ```hcl
   resource "aws_iam_openid_connect_provider" "github" {
     url            = "https://token.actions.githubusercontent.com"
     client_id_list = ["sts.amazonaws.com"]
     # Older AWS provider versions require thumbprint_list; supply GitHub's current thumbprint if so.
   }
   ```

   or check for an existing one:

   ```bash
   aws iam list-open-id-connect-providers --query 'OpenIDConnectProviderList[].Arn'
   ```

5. Check spot quotas (quota codes as of 2026; confirm in the Service Quotas console) and request
   SES production access for transactional mail:

   ```bash
   aws service-quotas get-service-quota --service-code ec2 --quota-code L-34B43A08 --query 'Quota.Value'  # standard spot vCPU
   aws service-quotas get-service-quota --service-code ec2 --quota-code L-3819A6DF --query 'Quota.Value'  # G and VT spot vCPU
   ```

## 3. Create the infrastructure repository

1. Create the private repository and clone it:

   ```bash
   gh repo create <org>/<proj>-infrastructure --private --clone
   cd <proj>-infrastructure
   ```

2. Create the directory tree in
   [examples/terraform/repo-layout.md](../../examples/terraform/repo-layout.md) (`modules/`,
   `envs/<env>/{bootstrap,core,platform,tenants}`, `backend.hcl`, `env.tfvars`, `tenants.tfvars`).
3. Copy [`examples/terraform/modules/service_account`](../../examples/terraform/modules/service_account/)
   and [`examples/terraform/modules/github_oidc_ecr`](../../examples/terraform/modules/github_oidc_ecr/)
   verbatim. Write the other modules from the module table in
   [the spec](../10-components/infrastructure-terraform.md#3-module-by-module-specification),
   applying the fixes in its [section 9](../10-components/infrastructure-terraform.md#9-design-weaknesses-to-fix-in-a-rebuild).
4. Add tooling and install the hooks:

   ```bash
   pre-commit install
   tflint --init
   ```

5. Write `README.md` now, not later. It must state: the stacks and their apply order, the
   prerequisites from step 1, the Secrets Manager names from step 5, the Flux repository, branch
   and path from step 11, and the Terraform-to-Flux contract table (copy the table from
   [the spec](../10-components/infrastructure-terraform.md#5-the-terraform-to-flux-contract) and
   keep it in sync).

Check: `pre-commit run --all-files` passes and `terraform -chdir=modules/service_account init -backend=false && terraform -chdir=modules/service_account validate` succeeds.

## 4. Choose inputs

Fill in [examples/terraform/variables.example.tfvars](../../examples/terraform/variables.example.tfvars)
and split it into `envs/<env>/env.tfvars`, `core/terraform.tfvars`, `platform/terraform.tfvars`
and `tenants.tfvars`. The decisions and their consequences are in the spec's
[inputs table](../10-components/infrastructure-terraform.md#6-inputs-a-new-deployer-must-choose).

Check: no `<placeholder>` remains.

```bash
grep -rn '<[a-z-]*>' envs/<env>/ && echo "placeholders remain" || echo "ok"
```

## 5. Pre-create Secrets Manager secrets

Create the secrets listed in
[examples/terraform/secrets-manager-prereqs.md](../../examples/terraform/secrets-manager-prereqs.md):
the Slack webhook (or a dummy URL) and `csdr-api` with a placeholder key. Add the OIDC client
secrets only if `enable_cognito = false`.

Check:

```bash
aws secretsmanager list-secrets --filters Key=name,Values="<proj>/<env>/" --query 'SecretList[].Name'
```

## 6. Bootstrap remote state

```bash
cd envs/<env>/bootstrap
terraform init
terraform plan -var-file=../env.tfvars -out=bootstrap.tfplan
terraform apply bootstrap.tfplan
terraform output
```

Write the bucket (and lock table, if you use DynamoDB locking) into `envs/<env>/backend.hcl`.
Bootstrap keeps a local state file. Store it safely (not in git), or move it into the new bucket:
add `backend "s3" {}` to the bootstrap stack and run
`terraform init -migrate-state -backend-config=../backend.hcl -backend-config="key=bootstrap/terraform.tfstate"`.

Check: `aws s3api get-bucket-versioning --bucket <proj>-<env>-tf-state-<region>` shows `Enabled`.

## 7. Apply core

```bash
cd ../core
terraform init -backend-config=../backend.hcl -backend-config="key=core/terraform.tfstate"
terraform plan -var-file=../env.tfvars -out=core.tfplan
terraform apply core.tfplan      # about 15-25 minutes, mostly EKS
```

Then connect `kubectl`:

```bash
aws eks update-kubeconfig --name <proj>-<env>-eks --region <region> --alias <proj>-<env>
kubectl get nodes                       # only fargate-ip-... nodes at this point
kubectl -n kube-system get pods         # coredns Running (on Fargate), ebs-csi controller
kubectl get ns                          # default, kube-system, karpenter, flux-system, ... per Fargate profiles
```

If `kubectl` is refused, the access entry does not match your role: check
`aws eks list-access-entries --cluster-name <proj>-<env>-eks`.

## 8. Apply platform (services)

The first apply needs two passes, because the Karpenter `EC2NodeClass` and `NodePool` CRDs only
exist after the Karpenter Helm chart is installed.

1. Initialise:

   ```bash
   cd ../platform
   terraform init -backend-config=../backend.hcl -backend-config="key=platform/terraform.tfstate"
   ```

2. Pass 1, Karpenter chart only (adjust the address to your module and resource names):

   ```bash
   terraform plan -var-file=../env.tfvars -var-file=../tenants.tfvars \
     -target=module.karpenter.helm_release.karpenter -out=pass1.tfplan
   terraform apply pass1.tfplan
   kubectl get crd | grep karpenter       # ec2nodeclasses, nodeclaims, nodepools
   kubectl -n karpenter get pods          # controller Running on Fargate
   ```

3. Pass 2, everything:

   ```bash
   terraform plan -var-file=../env.tfvars -var-file=../tenants.tfvars -out=pass2.tfplan
   terraform apply pass2.tfplan           # about 15-30 minutes: RDS, ACM validation, Cognito domain
   ```

   If ACM validation or the Cognito custom domain times out, run plan and apply again. The
   Cognito domain fails if the A record at the parent of `id.<env>.<domain>` does not resolve
   yet; wait for DNS and retry.

4. Pass 3, drift check:

   ```bash
   terraform plan -var-file=../env.tfvars -var-file=../tenants.tfvars -detailed-exitcode
   ```

   Exit code 0 means no changes. Exit code 2 on a fresh build means a perpetual diff; fix it now
   (the usual cause is an ECR Public token passed to the Karpenter Helm release).

Make the NodePool manifests `depends_on` the Helm release so later applies keep the order. With
`kubernetes_manifest` (instead of a `kubectl` provider) pass 1 is mandatory, because CRDs must
exist at plan time.

5. Apply each tenant stack the same way (`envs/<env>/tenants/<tenant>`, key
   `tenants/<tenant>/terraform.tfstate`), if you use them.

## 9. Verify the cluster

```bash
kubectl get ns argo monitoring db flux-system karpenter
kubectl -n argo get secret argo-values argo-client-secret argo-artifact-read-write db-admin argo csdr-api
kubectl -n argo get sa argo-workflow-sa -o jsonpath='{.metadata.annotations.eks\.amazonaws\.com/role-arn}{"\n"}'
kubectl -n monitoring get secret grafana-config && kubectl -n monitoring get sa loki
kubectl -n db get svc db-endpoint -o jsonpath='{.spec.externalName}{"\n"}'
kubectl -n flux-system get secret slack-webhook
kubectl get ns | grep web-app-ns && kubectl get secret -A | grep web-app-secret
kubectl get nodepools,ec2nodeclasses
kubectl get ec2nodeclass default -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}{"\n"}'   # True
kubectl -n aws-external-dns-helm get pods
```

Every object in the
[Terraform-to-Flux contract](../10-components/infrastructure-terraform.md#5-the-terraform-to-flux-contract)
must exist before step 11. `kubectl get nodes` still shows only Fargate nodes; Karpenter launches
EC2 nodes when pods are pending.

## 10. Publish the toolkit and app images

Terraform created the ECR repositories and one GitHub OIDC publish role per repository. Get them:

```bash
terraform -chdir=envs/<env>/platform output -json | jq '.ecr_repositories.value'
```

1. **Toolkit** (`csdr-cloud-spatial`). Its workflow `.github/workflows/build-test-docker.yml`
   pushes to ECR on push to `main`, on `release: created` and on manual dispatch, tagging
   `<git describe>` and, on `main`, `latest`. In your copy:
   - replace the role ARN and region in the `configure-aws-credentials` step with your publish role
     and `<region>`;
   - set the repository variable: `gh variable set AWS_ECR_REPO --repo <org>/csdr-cloud-spatial --body "<proj>/csdr-cloud-spatial"`;
   - run it: `gh workflow run build-test-docker.yml --repo <org>/csdr-cloud-spatial --ref main`.
2. **App** (`csdr-cloud-spatial-app`). Its workflow `.github/workflows/build-docker.yaml` pushes
   only on `v*.*.*` tags (or manual dispatch), tagging `vX.Y.Z` and `sha-<12 chars>`; there is no
   `latest`. In your copy:
   - replace the role ARN and region; set `AWS_ECR_REPO` to `<proj>/csdr-cloud-spatial-app`;
   - if your role trusts a GitHub environment subject, add `environment: ecr-publish` to the job;
   - push a tag that matches the package versions (CI runs a version-sync check):
     `git tag vX.Y.Z && git push origin vX.Y.Z`.
3. Record the image digests; pin them in the Flux overlays rather than moving tags:

   ```bash
   aws ecr describe-images --repository-name <proj>/csdr-cloud-spatial-app \
     --query 'sort_by(imageDetails,&imagePushedAt)[-1].[imageTags,imageDigest]'
   aws ecr describe-images --repository-name <proj>/csdr-cloud-spatial \
     --query 'sort_by(imageDetails,&imagePushedAt)[-1].[imageTags,imageDigest]'
   ```

If CI fails with `Not authorized to perform sts:AssumeRoleWithWebIdentity`, the token subject does
not match the role's `github_subjects`. The subject is printed by the `configure-aws-credentials`
step on failure; compare it with the trust policy.

## 11. Hand over to Flux

1. Prepare the Flux repository as described in
   [../10-components/cluster-flux-argo.md](../10-components/cluster-flux-argo.md): cluster path
   `clusters/<env>`, image references pointing at
   `<account-id>.dkr.ecr.<region>.amazonaws.com/<proj>/...` with the digests from step 10, and
   hostnames under your subdomains.
2. Choose the **one** branch Flux reconciles (`<deploy-branch>`) and write it into the README of
   both the infrastructure and the Flux repository, with the path. Flux applies whatever is on that
   branch; there is no promotion step unless you build one.
3. Bootstrap:

   ```bash
   export GITHUB_TOKEN=<token>   # used once to push manifests and register a deploy key; not stored in the cluster
   flux check --pre
   flux bootstrap github \
     --owner=<org> \
     --repository=<flux-repo> \
     --branch=<deploy-branch> \
     --path=clusters/<env> \
     --private=true \
     --personal=false
   ```

   The `flux-system` namespace already exists (Terraform created it with a Fargate profile, so the
   Flux controllers run on Fargate). Bootstrap commits `clusters/<env>/flux-system/` and registers
   a read-only SSH deploy key that Flux uses from then on.
4. Watch reconciliation:

   ```bash
   flux get sources git
   flux get kustomizations --watch           # all Ready=True, in dependency order
   flux get helmreleases -A                  # argo-workflows, argo-events, cert-manager, ingress-nginx, kube-prometheus-stack, loki, ...
   kubectl get nodes                         # Karpenter EC2 nodes appear as pods schedule
   ```

The web-app pods will crash-loop until steps 12 and 13 are done; the API fails fast when its
database is missing.

## 12. Create databases and roles

RDS holds one PostgreSQL instance. Terraform does not create the per-app databases. Create:

- database `argo`, owned by role `argo` (password in `argo/argo`), for Argo's workflow persistence;
- one database per web-app instance, owned by that instance's role. The role name must equal the
  `db_username` key of `<proj>-<instance>-web-app-secret`, and the password is the `db_password`
  key (also copied to `argo/<proj>-<instance>-db-web-app-secret`).
- the `postgis` and `pg_trgm` extensions in each app database, created by the master user,
  because on RDS creating PostGIS needs `rds_superuser` (the app's migrations then find them
  present).

Known issue (inferred): in the reference modules the copy in the `argo` namespace carries a
different `username` from the app secret's `db_username`. Use the app secret's value:

```bash
kubectl -n <proj>-<instance>-web-app-ns get secret <proj>-<instance>-web-app-secret \
  -o jsonpath='{.data.db_username}' | base64 -d; echo
```

Run this one-shot Job in the `argo` namespace, where the admin credentials are (the Flux
repository may instead keep an equivalent one-shot Argo workflow):

```yaml
apiVersion: batch/v1
kind: Job
metadata:
  name: create-databases
  namespace: argo
spec:
  backoffLimit: 0
  ttlSecondsAfterFinished: 3600
  template:
    spec:
      restartPolicy: Never
      containers:
        - name: psql
          image: postgres:17
          env:
            - { name: PGHOST, value: db-endpoint.db.svc.cluster.local }
            - { name: PGPORT, value: "5432" }
            - { name: PGDATABASE, value: postgres }
            - { name: PGSSLMODE, value: require }
            - name: PGUSER
              valueFrom: { secretKeyRef: { name: db-admin, key: username } }
            - name: PGPASSWORD
              valueFrom: { secretKeyRef: { name: db-admin, key: password } }
            - name: ARGO_PASSWORD
              valueFrom: { secretKeyRef: { name: argo, key: password } }
            - { name: APP_USER, value: "<app-db-user>" }   # db_username from the app secret
            - { name: APP_DB, value: "<app-db-name>" }     # DATABASE_NAME used by the app Deployment
            - name: APP_PASSWORD
              valueFrom: { secretKeyRef: { name: <proj>-<instance>-db-web-app-secret, key: password } }
          command: ["bash", "-ec"]
          args:
            - |
              psql -v ON_ERROR_STOP=1 -v argo_pw="$ARGO_PASSWORD" \
                   -v app_user="$APP_USER" -v app_pw="$APP_PASSWORD" -v app_db="$APP_DB" <<'SQL'
              SELECT format('CREATE ROLE %I LOGIN PASSWORD %L', 'argo', :'argo_pw')
                WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'argo') \gexec
              SELECT format('CREATE DATABASE %I OWNER %I', 'argo', 'argo')
                WHERE NOT EXISTS (SELECT 1 FROM pg_database WHERE datname = 'argo') \gexec
              SELECT format('CREATE ROLE %I LOGIN PASSWORD %L', :'app_user', :'app_pw')
                WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = :'app_user') \gexec
              SELECT format('CREATE DATABASE %I OWNER %I', :'app_db', :'app_user')
                WHERE NOT EXISTS (SELECT 1 FROM pg_database WHERE datname = :'app_db') \gexec
              \connect :"app_db"
              CREATE EXTENSION IF NOT EXISTS postgis;
              CREATE EXTENSION IF NOT EXISTS pg_trgm;
              SQL
```

```bash
kubectl apply -f create-databases.yaml
kubectl -n argo wait --for=condition=complete job/create-databases --timeout=300s
kubectl -n argo logs job/create-databases
```

Repeat the app part for each web-app instance. Restart Argo so the controller connects to its
database: `kubectl -n argo rollout restart deploy -l app.kubernetes.io/part-of=argo-workflows`
(adjust the selector to your release).

For an operator shell on the database, use a port-forward through an in-cluster TCP relay as
described in [../10-components/cluster-flux-argo.md](../10-components/cluster-flux-argo.md).

## 13. Run app migrations and seed

The app does not migrate on start-up. Run the migration as a Job with the same image and
database settings as the app Deployment (`csdr-cloud-spatial-app/docs/deployment.md`). The
working directory matters, because the migrations folder path is relative.

```yaml
apiVersion: batch/v1
kind: Job
metadata:
  name: app-migrate
  namespace: <proj>-<instance>-web-app-ns
spec:
  backoffLimit: 0
  ttlSecondsAfterFinished: 3600
  template:
    spec:
      restartPolicy: Never
      serviceAccountName: <proj>-<instance>-web-app-sa
      containers:
        - name: migrate
          image: <account-id>.dkr.ecr.<region>.amazonaws.com/<proj>/csdr-cloud-spatial-app@sha256:<digest>
          command: ["sh", "-c", "cd /app/backend/migrate && node index.js"]
          env:
            - { name: NODE_ENV, value: production }
            - { name: DATABASE_HOST, value: db-endpoint.db.svc.cluster.local }
            - { name: DATABASE_PORT, value: "5432" }
            - { name: DATABASE_NAME, value: "<app-db-name>" }
            - { name: DATABASE_SSL_MODE, value: require }
            - name: DATABASE_USER
              valueFrom: { secretKeyRef: { name: <proj>-<instance>-web-app-secret, key: db_username } }
            - name: DATABASE_PASSWORD
              valueFrom: { secretKeyRef: { name: <proj>-<instance>-web-app-secret, key: db_password } }
            - name: BETTER_AUTH_SECRET
              valueFrom: { secretKeyRef: { name: <proj>-<instance>-web-app-secret, key: better_auth_secret } }
```

```bash
kubectl apply -f app-migrate.yaml
kubectl -n <proj>-<instance>-web-app-ns wait --for=condition=complete job/app-migrate --timeout=600s
kubectl -n <proj>-<instance>-web-app-ns logs job/app-migrate
```

Seed once to create the bootstrap organisation and the first super admin: copy the Job, name it
`app-seed`, change the command to `cd /app/backend/seed && node index.js`, and add
`INITIAL_USER_EMAIL`, `INITIAL_USER_NAME` and `INITIAL_USER_PASSWORD` (from a temporary Kubernetes
Secret you delete afterwards). The seed skips itself if the bootstrap organisation already exists.
It also inserts sample records (a sample category, indicators, dataset, geometries and product);
delete them in the UI on a production instance. *Inferred:* the app has no separate
"create admin" command, so the seed is the supported way to create the first super admin.

Then restart the app and check:

```bash
kubectl -n <proj>-<instance>-web-app-ns rollout restart deploy
kubectl -n <proj>-<instance>-web-app-ns rollout status deploy --timeout=300s
curl -sS https://<app-host>/api/v0/readiness      # 200 when the DB is reachable
curl -sS https://<app-host>/api/v0/version        # build metadata and applied migration count
```

Every later release runs the migration Job **before** rolling out the new image. Migrations are
forward-only and must stay compatible with the previous release.

## 14. First login, 2FA and the API key

1. Sign in at `https://<app-host>/login` as the seeded super admin.
2. Enable two-factor authentication for that user (the console's two-factor dialog). In
   production, writes by a user without 2FA, including API-key writes, are refused.
3. Prefer a dedicated machine user for the pipeline: invite a user, make it `org_admin` of the
   organisation that will own the datasets, sign in as it and enable 2FA.
4. As that user, create an API key at `https://<app-host>/console/me/api-keys`. Copy it once.
5. Store it and push it into the cluster:

   ```bash
   aws secretsmanager put-secret-value --secret-id "<proj>/<env>/argo/csdr-api" \
     --secret-string '{"CSDR_API_HOSTNAME":"https://<app-host>","CSDR_API_KEY":"<api-key>"}'
   cd envs/<env>/platform
   terraform plan -var-file=../env.tfvars -var-file=../tenants.tfvars \
     -target=module.argo.kubernetes_secret.csdr_api -out=csdr-api.tfplan
   terraform apply csdr-api.tfplan
   kubectl -n argo get secret csdr-api -o jsonpath='{.data.csdr-api-hostname}' | base64 -d; echo
   ```

Also set the app's runtime flags for public viewing and data origins
(`ACCESS_CONTROL_ALLOW_ANONYMOUS_PUBLIC`, `PMTILES_ALLOWED_ORIGINS`, `TRUSTED_ORIGINS`) in the Flux
overlay; see [connecting-the-app-to-data.md](connecting-the-app-to-data.md).

## 15. Run the first workflow

A smoke test that proves IRSA, Karpenter, the toolkit image and the data bucket:

```yaml
apiVersion: argoproj.io/v1alpha1
kind: Workflow
metadata:
  generateName: smoke-s3-
  namespace: argo
spec:
  serviceAccountName: argo-workflow-sa
  entrypoint: main
  ttlStrategy:
    secondsAfterCompletion: 3600
  templates:
    - name: main
      nodeSelector:
        karpenter.sh/capacity-type: spot
      container:
        image: <account-id>.dkr.ecr.<region>.amazonaws.com/<proj>/csdr-cloud-spatial@sha256:<digest>
        command: ["bash", "-ec"]
        args:
          - |
            aws sts get-caller-identity --query Arn --output text   # assumed-role/svc-<proj>-<env>-argo-workflow-sa/...
            aws s3 ls s3://<data-bucket>/ | head
            csdr --help > /dev/null && echo "toolkit OK"
        resources:
          requests: { cpu: 500m, memory: 512Mi }
```

```bash
argo submit -n argo smoke.yaml --watch       # or: kubectl create -f smoke.yaml
kubectl get nodeclaims                       # a spot node was launched if none had room
```

Then run a real WorkflowTemplate that posts provenance to the app with the API key:
[../30-processing/running-a-workflow.md](../30-processing/running-a-workflow.md) and
[../30-processing/publishing-workflows-with-provenance.md](../30-processing/publishing-workflows-with-provenance.md).

## 16. DNS, TLS and SSO checks

```bash
dig +short NS <env>.<domain>                  # the child zone's name servers (delegation works)
dig +short <app-host>                         # resolves to the ingress load balancer
kubectl -n aws-external-dns-helm logs -l app=aws-external-dns-helm --tail=50
kubectl get ingress -A
kubectl get certificate -A                    # READY True for every host
curl -sS https://<app-host>/api/v0/healthcheck
curl -sI https://argo.<env>.<domain>          # served over a valid certificate; login goes to https://id.<env>.<domain>
```

| Symptom | Likely cause |
|---|---|
| No DNS record for a host | external-dns `domainFilters` does not include that zone, or the Ingress lacks the hostname annotation |
| Certificate stuck, `kubectl describe challenge -A` shows HTTP-01 failures | DNS not yet pointing at the load balancer, or the ingress class name differs from the ClusterIssuer solver |
| Let's Encrypt rate-limit errors | Too many retries against production; switch the Ingress to the staging issuer until it works |
| Argo or Grafana login loops | Redirect URL in `argo-values` or `grafana-config` does not match the hostname, or the user is not in the Cognito group |

Create SSO users (the pool is admin-create-only) and give them access:

```bash
POOL=$(aws cognito-idp list-user-pools --max-results 20 --query "UserPools[?Name=='<proj>-<env>-cognito-user-pool'].Id" --output text)
aws cognito-idp admin-create-user --user-pool-id "$POOL" --username <email> \
  --user-attributes Name=email,Value=<email> Name=email_verified,Value=true
aws cognito-idp admin-add-user-to-group --user-pool-id "$POOL" --username <email> --group-name argo-users
aws cognito-idp admin-add-user-to-group --user-pool-id "$POOL" --username <email> --group-name grafana-admin
```

## 17. Cost controls

| Control | Where | Setting |
|---|---|---|
| Consolidation | default NodePool | `consolidationPolicy: WhenEmptyOrUnderutilized`, `consolidateAfter` 30 s to a few minutes |
| Spot first | default NodePool and workflow `nodeSelector` | allow `spot` and `on-demand` in the pool; workflows select `spot` |
| Hard ceiling | every NodePool | `limits.cpu` (and `limits.memory`); GPU pools `limits: {"nvidia.com/gpu": N}` |
| GPU pool | GPU NodePool | taint `nvidia.com/gpu=true:NoSchedule`, consolidate when empty, small limit; disable it if unused |
| Root disk | EC2NodeClass | block device name matching the AMI family, large enough for image layers |
| Workflow pods | WorkflowTemplates | `ttlStrategy`, `podGC`, image pinned by digest with `imagePullPolicy: IfNotPresent`; avoid per-minute polling CronWorkflows, each run is a pod and can launch a node |
| Network | `vpc` | no ECS or RDS interface endpoints; ECR endpoints only if pull traffic justifies them; release unused Elastic IPs |
| Budget alarm | AWS Budgets | a monthly cost budget with an email alert at 80% and 100% |

Watch: `kubectl get nodeclaims -o wide`, Cost Explorer grouped by the `project` and `env` tags.
The baseline and cost breakdown are in
[the spec](../10-components/infrastructure-terraform.md#8-cost-notes).

## 18. Teardown

Order matters, because Kubernetes created AWS resources that Terraform does not know about.

1. Stop Flux from re-creating things, then delete its workloads so their load balancers and
   volumes are released:

   ```bash
   flux suspend kustomization flux-system
   # delete child Kustomizations in reverse dependency order; with prune: true Flux removes what they applied
   flux delete kustomization apps --silent
   flux delete kustomization workflows --silent
   flux delete kustomization infra-configs --silent
   flux delete kustomization infra-controllers --silent
   kubectl get svc -A --field-selector spec.type=LoadBalancer    # must be empty
   kubectl get pvc -A                                             # delete any left
   ```

2. Let Karpenter remove its nodes, then remove Flux:

   ```bash
   kubectl delete nodepools --all
   kubectl get nodeclaims                    # wait until empty
   flux uninstall --silent
   ```

3. Destroy tenant stacks, then platform. First set `rds_deletion_protection = false` and apply.
   Buckets carry `prevent_destroy`: to keep data, `terraform state rm` them; to delete them, remove
   the lifecycle block and empty them (all versions) first. Repositories need `force_delete = true`
   or must be emptied.

   ```bash
   cd envs/<env>/platform
   terraform plan -destroy -var-file=../env.tfvars -var-file=../tenants.tfvars -out=destroy.tfplan
   terraform apply destroy.tfplan
   ```

4. Destroy core (`envs/<env>/core`, same pattern). If the VPC refuses to delete, look for leftover
   load balancers, ENIs and security groups created by Kubernetes or Karpenter.
5. Empty the versioned state bucket, then destroy bootstrap with its local state:

   ```bash
   python3 -c 'import boto3; boto3.resource("s3").Bucket("<proj>-<env>-tf-state-<region>").object_versions.delete()'
   ```

6. Clean up what Terraform never owned: the pre-created Secrets Manager secrets
   (`--force-delete-without-recovery`), Cognito users (gone with the pool), CloudWatch log groups,
   Elastic IPs, the GitHub OIDC provider (if no other stack uses it), the Flux deploy key on GitHub.

Check: `aws resourcegroupstaggingapi get-resources --tag-filters Key=project,Values=<proj> --query 'ResourceTagMappingList[].ResourceARN'`
returns nothing you did not mean to keep.

## Related

- [../10-components/infrastructure-terraform.md](../10-components/infrastructure-terraform.md): the spec this procedure builds
- [../10-components/cluster-flux-argo.md](../10-components/cluster-flux-argo.md): what Flux installs and how
- [../../examples/terraform/README.md](../../examples/terraform/README.md): layout, tfvars, secrets and modules
- [secrets-and-identity.md](secrets-and-identity.md): every secret and identity in the system
- [connecting-the-app-to-data.md](connecting-the-app-to-data.md): app settings for reading data from S3
- [deployment-tiers.md](deployment-tiers.md): when to use EKS rather than a single VM
- [new-project-deployment.md](new-project-deployment.md): adding a tenant to an existing environment
- [shared-infra-change-management.md](shared-infra-change-management.md): changing a running environment safely
- [../30-processing/running-a-workflow.md](../30-processing/running-a-workflow.md): running real workflows
