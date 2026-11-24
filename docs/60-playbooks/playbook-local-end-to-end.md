# Playbook: local end to end

**Outcome.** The app runs locally, a geometries run is registered from the toolkit and set as the
main run.

Prerequisite: [playbook-bootstrap-workspace.md](playbook-bootstrap-workspace.md).

1. Follow [../20-deployment/local-development.md](../20-deployment/local-development.md) sections 2
   and 3: start the app, migrate, seed, create an API key, install the toolkit, export the
   environment including `IMAGE_REPO` and `IMAGE_TAG`.
2. In the console create a Geometries entry named for the boundary set and copy its ID.
3. Run the geometry sequence from
   [../30-processing/running-a-workflow.md](../30-processing/running-a-workflow.md) with local
   targets under `./cache/`, ending with `csdr provenance geometry ... --post-to-database
   --post-geometry-outputs`.
4. Verify: `GET /api/v0/geometries/<id>/runs` lists the run; `GET /api/v0/geometries-run/<run-id>/outputs?size=5`
   returns features; the provenance JSON exists beside the parquet.
5. Set the main run: `POST /api/v0/geometries-run/<run-id>/set-as-main-run` with `x-api-key`.
6. Open the run page in the console. Expect the Lineage tab to show the steps. Expect no map,
   because local paths are not fetchable by the browser (see
   [../20-deployment/connecting-the-app-to-data.md](../20-deployment/connecting-the-app-to-data.md)).
7. Optional: repeat with a dataset (`csdr stac index` or the GMW sequence) and a product at coarse
   resolution for one boundary, then `refresh-summary`.
8. Report: commits used, run IDs created, anything in the documents that did not match.
