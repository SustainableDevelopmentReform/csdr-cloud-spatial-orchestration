# Secrets Manager prerequisites

**Purpose:** List the AWS Secrets Manager secrets that must exist before the first Terraform
apply, with recommended names, value shapes and creation commands.

**Read this when:** you are about to run the first `plan` of the platform (services) stack, or a
plan fails with `ResourceNotFoundException` from an `aws_secretsmanager_secret_version` data
source.

Terraform reads these secrets with data sources and copies them into Kubernetes Secrets. It does
not create them, so `plan` fails until they exist. Every name below starts with `<proj>/<env>/`
(the `secrets_prefix` input in [variables.example.tfvars](variables.example.tfvars)). The
reference repository uses short, account-global names instead; that collides as soon as a second
environment shares the account, so do not copy that pattern. Whatever names you choose, pass them
to the modules as variables rather than hard-coding them.

## Required before the first apply

| Recommended name | Value shape | Copied to (Kubernetes) | Required when |
|---|---|---|---|
| `<proj>/<env>/flux/slack-webhook` | Plain string: a Slack incoming-webhook URL | `flux-system/slack-webhook`, key `address` | Always. Use a dummy URL such as `https://hooks.slack.com/services/none` if you do not use Slack. |
| `<proj>/<env>/argo/csdr-api` | JSON, see below | `argo/csdr-api`, keys `csdr-api-hostname`, `csdr-api-key` | Always. A placeholder key is fine for the first apply; replace it once the app is running. |
| `<proj>/<env>/argo/oidc-client` | JSON `{"client_id": "<client-id>", "client_secret": "<client-secret>"}` | `argo/argo-client-secret`, keys `client-id`, `client-secret` | Only when `enable_cognito = false` (you bring your own OIDC client for Argo SSO). |
| `<proj>/<env>/grafana/oidc-client` | JSON `{"client_id": "<client-id>", "client_secret": "<client-secret>"}` | `monitoring/grafana-config`, keys `client_id`, `client_secret` | Only when `enable_cognito = false`. |

The reference modules store the OIDC clients as a single `<client-id>:<client-secret>` string and
split it on `:`. JSON is safer (a client secret may contain `:`); use `jsondecode()` in a rebuild.

`<proj>/<env>/argo/csdr-api` value:

```json
{
  "CSDR_API_HOSTNAME": "https://<app-host>",
  "CSDR_API_KEY": "<api-key>"
}
```

`CSDR_API_HOSTNAME` is the full base URL including the scheme, with no trailing path. The toolkit
appends `/api/v0/...` to it (`csdr-cloud-spatial/csdr/app_integration.py`). The key must belong
to an app user who is `org_admin` or `super_admin` of the organisation that owns the datasets and
who has two-factor authentication enabled; otherwise the API refuses writes in production.

Not needed in a rebuild: the reference repository also reads a GitHub deploy key for the legacy
AWS Batch stack. Do not build that stack.

## Create them

```bash
export AWS_PROFILE=<profile>
export AWS_REGION=<region>
P="<proj>/<env>"

aws secretsmanager create-secret --name "$P/flux/slack-webhook" \
  --secret-string 'https://hooks.slack.com/services/<your-webhook-path>'

aws secretsmanager create-secret --name "$P/argo/csdr-api" \
  --secret-string '{"CSDR_API_HOSTNAME":"https://<app-host>","CSDR_API_KEY":"placeholder-replace-after-first-login"}'

# Only with enable_cognito = false:
# aws secretsmanager create-secret --name "$P/argo/oidc-client" \
#   --secret-string '{"client_id":"<client-id>","client_secret":"<client-secret>"}'
# aws secretsmanager create-secret --name "$P/grafana/oidc-client" \
#   --secret-string '{"client_id":"<client-id>","client_secret":"<client-secret>"}'
```

Check:

```bash
aws secretsmanager list-secrets --filters Key=name,Values="$P/" --query 'SecretList[].Name'
```

## Rotating or replacing a value

Terraform reads the value at plan time, so a change in Secrets Manager reaches Kubernetes only on
the next apply of the stack that reads it. After you create the real API key in the app:

```bash
aws secretsmanager put-secret-value --secret-id "$P/argo/csdr-api" \
  --secret-string '{"CSDR_API_HOSTNAME":"https://<app-host>","CSDR_API_KEY":"<api-key>"}'
cd envs/<env>/platform
terraform plan -var-file=../env.tfvars -target=module.argo.kubernetes_secret.csdr_api -out=csdr-api.tfplan
terraform apply csdr-api.tfplan
```

Use `-target` here only because the change is a single known resource; run a full plan
afterwards and check it is clean. A better long-term design is the External Secrets Operator
(installed by Flux) syncing Secrets Manager into Kubernetes, which takes Terraform out of the
secret-rotation path.

## Secrets Terraform creates (for reference, do not pre-create)

| Recommended name | Content | Created by |
|---|---|---|
| `<proj>/<env>/rds/master` | JSON `username`, `password`, `engine`, `host`, `port`, `dbname`, `dbInstanceIdentifier` | `rds` |
| `<proj>/<env>/argo/db-password` | Password of the `argo` database role | `argo` |
| `<proj>/<env>/argo/oidc-client` | Cognito client for Argo | `argo` (when `enable_cognito = true`) |
| `<proj>/<env>/grafana/oidc-client` | Cognito client for Grafana | `monitoring` (when `enable_cognito = true`) |
| `<proj>/<env>/web-app/<instance>` | JSON `db-password`, `better-auth-secret` | `web_app` |

A deleted secret stays in a recovery window (7 to 30 days) and blocks re-creating the same name.
During teardown and rebuild use
`aws secretsmanager delete-secret --secret-id <name> --force-delete-without-recovery`, or set
`recovery_window_in_days = 0` on non-production secrets.

## Related

- [docs/10-components/infrastructure-terraform.md](../../docs/10-components/infrastructure-terraform.md#5-the-terraform-to-flux-contract): where each secret ends up
- [docs/20-deployment/aws-eks.md](../../docs/20-deployment/aws-eks.md): when in the procedure to create them
- [docs/20-deployment/secrets-and-identity.md](../../docs/20-deployment/secrets-and-identity.md): all secrets and identities across components
- [variables.example.tfvars](variables.example.tfvars): the `secrets_prefix` input
