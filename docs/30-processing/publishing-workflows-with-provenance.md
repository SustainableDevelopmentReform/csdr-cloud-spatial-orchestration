# Publishing workflow templates with provenance

**Purpose.** Define how the workflow that produced a run is published alongside the run's
provenance, so that templates are public and viewable in the app without making the GitOps
repository public.
**Read this when** you are writing or changing a `WorkflowTemplate`, extending the provenance
step, or adding a viewer in the app.

## The problem

The Argo `WorkflowTemplate`s are the executable definition of each pipeline. They live in the
private Flux repository because that repository also holds environment-specific manifests. The
provenance record already links to the **code** (`imageCode`, `workflowDag[].source.github`) and
to the **image** (`imageTag`), but not to the **orchestration** that invoked the code with those
parameters. A reader of the console can see the ordered commands but cannot see the template, its
retry policy, its resource requests or its parameter defaults.

## Design decision

**Publish the rendered template as a file beside the provenance JSON, in the same storage prefix,
and reference it from the provenance.** This needs no new infrastructure, works for every tier, and
is readable by the browser with the same bucket rules as the data.

```text
<data-bucket>/products/<slug>/<version>/runs/<run-id>/<indicator>/
  <product-id>.parquet
  <product-id>.parquet.provenance.json          <- gains "workflowTemplateUrl"
  <product-id>.parquet.workflow.yaml            <- the rendered WorkflowTemplate (or local script)
```

The same for datasets (`<index>.parquet.workflow.yaml`) and geometries
(`<layer>.parquet.workflow.yaml`).

### What goes in the file

- For Argo runs: the `WorkflowTemplate` manifest as submitted, after a scrub step that removes
  anything environment-specific that is not already public: registry hostnames, secret names other
  than the documented contract names, annotations with internal hostnames. Parameters that are data
  (entity IDs, bucket URLs under the public prefix, versions, indicator JSON, years, load kwargs)
  stay, because they are what makes the record reproducible and they are already in `workflowDag`.
- For VM or local runs: the shell script, Makefile target or notebook export that ran the steps.
  The format is whatever ran; the extension says what it is (`.workflow.sh`, `.workflow.yaml`,
  `.workflow.ipynb`).

### Provenance fields

Add to the provenance JSON and the run `provenanceJson`:

| Field | Type | Meaning |
|---|---|---|
| `workflowTemplateUrl` | string | URL of the published workflow file, `s3://` or `https://`, same rules as `provenanceUrl` |
| `workflowTemplateKind` | string | `argo-workflowtemplate`, `shell`, `makefile`, `notebook`, `other` |
| `workflowTemplateName` | string | The template name or script name as run, e.g. `products-gmw` |
| `workflowTemplateDigest` | string | `sha256:` of the published file, so a reader can check the copy matches |

These are additive. The app's run create schema strips unknown keys from the top-level run body,
but `provenanceJson` is stored verbatim, so no app change is needed to **store** them. A viewer is
a presentation change only (see below).

### How the file gets there

Two implementation options; the first is recommended because it requires no new privileges.

1. **The workflow publishes itself.** The last step before `provenance` in each template is a small
   step that fetches its own `WorkflowTemplate` from the Argo API (the workflow's service account
   already has read on templates in the reference RBAC), scrubs it, writes it to the target
   prefix, and emits the URL and digest as output parameters. The `provenance` step receives them
   as `--workflow-template-url`, `--workflow-template-kind`, `--workflow-template-name`,
   `--workflow-template-digest`, which the toolkit's `provenance` commands gain as optional options
   that pass through to the JSON. In Argo, `{{workflow.templateName}}`... is not available for a
   `WorkflowTemplate` ref directly, so the step uses `kubectl get workflowtemplate <name> -o yaml`
   or the Argo REST API with the workflow's token.
2. **CI publishes templates on merge.** The GitOps repository's CI renders every public template,
   scrubs it, and uploads it to `<data-bucket>/workflows/<template-name>/<git-sha>.yaml`. The
   provenance step then only needs the template name and the git SHA of the GitOps repository
   (passed as workflow parameters) to construct the URL. This gives one copy per template version
   rather than one per run, but requires CI to hold a write role on the bucket.

Both are compatible with the planned compact generic template: when ingestion becomes one template
parameterised by source type, the published file is that one template plus the parameters already
recorded in `workflowDag`.

### Toolkit change

Add four optional options to `csdr provenance dataset|geometry|product` and write them into the
provenance dict when present. Nothing else in the toolkit changes. Until the toolkit has them,
workflows can still publish the file; only the reference from the JSON is missing.

### App change (presentation only)

The run pages' Lineage tab already renders `workflowDag` and `workflowDagSimple`. Add a
"Workflow" panel that, when `provenanceJson.workflowTemplateUrl` is present, shows the kind, name
and digest, offers the URL as an external link, and optionally fetches and displays the file with
syntax highlighting. The fetch uses the same `s3://` to `https://` rewrite and the same CORS
requirements as data files. While there, render `provenanceJson`, `provenanceUrl`, `imageCode` and
`imageTag` in view mode, since they are stored but not currently displayed (checked 2026-11,
`csdr-cloud-spatial-app@580f2c2`). No API or schema change.

## Scrub rules for published templates

Remove or replace before writing the file:

- Registry hostnames: replace with `<registry>`.
- Secret names other than the documented contract names (`csdr-api`), and all `secretKeyRef` keys
  other than `csdr-api-hostname`/`csdr-api-key`.
- Ingress hostnames and any annotation that names internal infrastructure.
- Anything in a private bucket. If a template reads from a private prefix, publish the template but
  leave the private URL as `<private-source>`; the `workflowDag` already redacts nothing today, so
  check that private templates write their own scrubbed `workflowDag` labels.

Keep: image tag (public), entity IDs, public bucket URLs, parameters, resources, retries, deadlines,
node selectors. These are the reproducibility record.

## Related

- [workflow-templates.md](workflow-templates.md)
- [../00-overview/data-model.md](../00-overview/data-model.md)
- [../10-components/web-app.md](../10-components/web-app.md)
- [../../examples/provenance/README.md](../../examples/provenance/README.md)
