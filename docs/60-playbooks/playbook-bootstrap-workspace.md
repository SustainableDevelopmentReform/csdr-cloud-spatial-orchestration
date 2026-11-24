# Playbook: bootstrap the workspace

**Outcome.** The public repositories are present, the tools are installed and the credentials you
need are confirmed, before any other playbook.

1. Confirm the orchestration repository is your working directory and read `AGENTS.md`.
2. Check for the public repositories beside it. If missing, clone them:
   ```bash
   ls ../csdr-cloud-spatial ../csdr-cloud-spatial-app 2>/dev/null || {
     git clone https://github.com/SustainableDevelopmentReform/csdr-cloud-spatial.git ../csdr-cloud-spatial
     git clone https://github.com/SustainableDevelopmentReform/csdr-cloud-spatial-app.git ../csdr-cloud-spatial-app
   }
   ```
3. Record the commits you are working against: `git -C ../csdr-cloud-spatial rev-parse --short HEAD`
   and the same for the app. Compare with the "checked" commits in the component documents; if
   newer, expect drift and verify claims before relying on them.
4. If the clones live in a cloud-synced folder, run `git config core.fileMode false` in each.
5. Confirm tools for the task you are about to do (see each playbook). Minimum: `git`, `docker`,
   `node` 20.17+, `pnpm` 9.12, `python3` 3.11+, `uv`, `gdal`, `tippecanoe`.
6. If the task touches AWS, confirm identity without changing anything:
   `aws sts get-caller-identity`. Note the account and role. Do not proceed against an account you
   did not expect.
7. If the task touches a cluster: `aws eks update-kubeconfig --name <cluster> --region <region>`
   then `kubectl get nodes`. Treat everything as read-only until a playbook says otherwise.
8. If the task touches an app instance: `curl -s https://<app-host>/api/v0/healthcheck` and note the
   version. The OpenAPI document is at `/api/v0/doc`.
9. Do not read, copy or print secrets. If a playbook needs an API key, obtain it from the
   documented secret location and use it only in environment variables.
10. The private Terraform and Flux repositories are not assumed to be available. If you have them,
    treat their contents as sensitive and never copy identifiers into this repository.
