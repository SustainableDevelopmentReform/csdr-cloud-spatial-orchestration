# Playbook: change the shared infrastructure

**Outcome.** A change to the shared Terraform or Flux repository that is scoped, reviewed, applied
once and recorded.

Prerequisite: read
[../20-deployment/shared-infra-change-management.md](../20-deployment/shared-infra-change-management.md).

1. State the logical change in one sentence. If it is several independent changes, split them. If
   it is several artefacts of one release, keep them in one pull request.
2. Confirm every file you will touch is tenant-scoped (if tenant work) or platform-scoped (if
   platform work). If you must edit a shared list, say so in the pull request and prefer computing
   it from a map.
3. Branch `<proj>/<topic>` or `platform/<topic>`.
4. Terraform: `terraform plan` on the affected stack. Confirm only your resources change. If
   unrelated drift appears, stop and raise it separately; apply with `-target` on your resources
   only if you proceed.
5. Flux: render with `kubectl kustomize` for every affected overlay and diff against the current
   branch. Run the manifest-check CI locally if present. Confirm images are digest-pinned and no
   literal secrets are present.
6. Open the pull request with the template in the change-management document, including the plan
   or render summary and the rollback.
7. On approval: Terraform is applied once by the merger and the apply is recorded in the pull
   request. Flux deploys on merge to the deploy branch; watch `flux get kustomizations` and the
   affected HelmReleases or Deployments until `Ready`.
8. Verify the intended effect with a read-only check (an API call, a `kubectl get`, a bucket
   listing) and record it.
9. Delete the branch.
