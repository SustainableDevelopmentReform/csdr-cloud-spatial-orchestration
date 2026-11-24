# Playbook: add a dataset and product

**Outcome.** A new dataset and product, with indicators, processed and visible in the console with
provenance.

Prerequisite: a running app instance and an API key for an organisation admin with 2FA.

1. Classify the source with the decision table in
   [../30-processing/adding-a-dataset.md](../30-processing/adding-a-dataset.md). If it is STAC or a
   zipped boundary archive, no toolkit code is needed.
2. Decide placement for each step with
   [../30-processing/compute-placement.md](../30-processing/compute-placement.md). Validate locally at
   coarse resolution for one boundary first.
3. In the console (or via `POST /api/v0/...`): create the Dataset, the Geometries if new, the
   Indicator category and Indicators (IDs must equal the toolkit's indicator keys), and the Product
   linking dataset and geometries. Copy all IDs.
4. If toolkit code is needed: add the module following the pattern files named in
   adding-a-dataset.md, add Makefile targets, add the indicator key to `KNOWN_INDICATORS`, open a
   pull request to the toolkit, wait for the image to publish, note the tag.
5. Run the sequence in
   [../30-processing/running-a-workflow.md](../30-processing/running-a-workflow.md): dataset
   (capture the dataset run ID), then product (dataset run ID and geometries run ID), each ending
   with the provenance step.
6. If running on the cluster: write the `WorkflowTemplate`(s) from
   [../../examples/argo/](../../examples/argo/) following
   [../30-processing/workflow-templates.md](../30-processing/workflow-templates.md), batch the
   fan-out, pin the image, open a pull request to the Flux repository, submit with `argo submit
   --from workflowtemplate/<name>` after it reconciles.
7. Finish via the API: `set-as-main-run` on the dataset run and product run,
   `POST /api/v0/product-run/<id>/refresh-summary`, then set visibility.
8. Verify: `GET /api/v0/product/<id>` shows `mainRunId`; `GET /api/v0/product-run/<id>/outputs/export?indicatorId=<key>`
   returns values; the console product page renders the map and chart; the Lineage tab shows the
   steps.
9. Report: IDs, run IDs, image tag used, storage prefixes written, any gotchas hit.
