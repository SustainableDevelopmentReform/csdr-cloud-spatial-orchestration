# 10 Components

Reference documents for each component: what it is, how it is built, how it is configured, what it
does and does not do, and its known issues at the time of checking.

| Document | Component | Repository |
|---|---|---|
| [processing-toolkit.md](processing-toolkit.md) | `csdr` CLI, image, provenance, API registration | `csdr-cloud-spatial` (public) |
| [web-app.md](web-app.md) | Console, REST API, data model, deployment contract | `csdr-cloud-spatial-app` (public) |
| [infrastructure-terraform.md](infrastructure-terraform.md) | AWS resources, module spec, Terraform-to-Flux contract | `csdr-cloud-spatial-terraform` (private; rebuild from this spec) |
| [cluster-flux-argo.md](cluster-flux-argo.md) | Flux layout, Argo Workflows and Events, monitoring, app overlays | `csdr-cloud-spatial-flux` (private; rebuild from this spec) |

If the public repositories are not available beside this one, clone them first:

```bash
git clone https://github.com/SustainableDevelopmentReform/csdr-cloud-spatial.git
git clone https://github.com/SustainableDevelopmentReform/csdr-cloud-spatial-app.git
```
