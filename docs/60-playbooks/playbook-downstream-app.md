# Playbook: build a downstream application

**Outcome.** An application that reads a deployment's API correctly: versions resolved through main
runs, values fetched efficiently, provenance carried through, failure modes handled.

1. Read [../50-downstream/building-on-the-api.md](../50-downstream/building-on-the-api.md) and the
   worked example in
   [../50-downstream/example-ocean-accounts-dashboard.md](../50-downstream/example-ocean-accounts-dashboard.md).
2. Confirm access: `GET <base>/api/v0/healthcheck`, then `GET /api/v0/product?page=1&size=50`
   anonymously. If products you need return 404, their visibility is not public; ask the deployment
   owner rather than working around it.
3. Discover: list products, resolve each `mainRunId`, confirm the products you will join share one
   geometries run.
4. Fetch values with `GET /api/v0/product-run/<mainRunId>/outputs/export?indicatorId=...` and
   geometries with the paginated outputs endpoint or vector tiles. Loop on `pageCount`.
5. Record the run IDs you read with every saved or exported result, and link each figure to
   `/console/product/<id>` and the immutable run pages.
6. Put a cache or snapshot in front of the API; respect the per-IP rate limit; retry only on 408,
   429 and 5xx with backoff.
7. If the browser must call the API directly, ask the deployment owner to add your origin to
   `TRUSTED_ORIGINS`; otherwise use a server-side façade and keep any key server-side.
8. Add a monitor that asserts the products you depend on are still public and their main runs
   have the expected time points.
9. Start from `examples/downstream/sdf_client.py` or `sdf-fetch.mjs` if useful.
10. Report: endpoints used, run IDs pinned or followed, caching strategy, visibility dependencies.
