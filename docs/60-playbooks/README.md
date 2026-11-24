# 60 Playbooks

Step-by-step runbooks for agents. Each playbook is a checklist that links to the detailed documents
rather than repeating them. Execute in order; stop and report when a check fails.

| Playbook | Outcome |
|---|---|
| [playbook-bootstrap-workspace.md](playbook-bootstrap-workspace.md) | Repositories present, tools installed, credentials confirmed |
| [playbook-local-end-to-end.md](playbook-local-end-to-end.md) | App running locally, one geometry run registered and set as main |
| [playbook-new-aws-deployment.md](playbook-new-aws-deployment.md) | A new AWS environment with cluster, app and a first workflow |
| [playbook-new-project-deployment.md](playbook-new-project-deployment.md) | A project instance on shared infrastructure, with its repositories and identities |
| [playbook-add-dataset-and-product.md](playbook-add-dataset-and-product.md) | A new dataset, product and indicators, visible in the console |
| [playbook-infra-change.md](playbook-infra-change.md) | A change to the shared Terraform or Flux repository, applied safely |
| [playbook-downstream-app.md](playbook-downstream-app.md) | A downstream application reading the API correctly |
