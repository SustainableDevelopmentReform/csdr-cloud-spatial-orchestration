# Glossary

**Purpose.** One place for the words this guide uses, so agents and people use them the same way.
**Read this when** a term is unfamiliar or two documents seem to disagree.

| Term | Meaning |
|---|---|
| **SDF, Spatial Data Framework** | The product name of the framework. The repositories use the prefix `csdr-cloud-spatial`. The two names refer to the same thing. |
| **CSDR** | Centre for Sustainable Development Reform, UNSW. Appears in the `csdr` CLI name and environment variables such as `CSDR_API_KEY`. |
| **Toolkit** | The public Python package and `csdr` CLI in `csdr-cloud-spatial`. Also "the processing toolkit", "the engine". |
| **App** | The public web console plus API in `csdr-cloud-spatial-app`. Also "the catalogue app". |
| **Instance** | One running copy of the app with its own hostname, database and secrets, e.g. a development instance, a production instance, a project instance. Several instances can share one cluster and one database server. |
| **Dataset** | Source data to analyse. |
| **Geometries, boundaries** | A set of polygons used to segment data. The API says `geometries`; the console says *boundaries*. |
| **Product** | A dataset combined with a geometries set. |
| **Indicator** | A variable computed for a product per boundary per time point. *Measured* indicators come from processing; *derived* indicators are expressions over measured ones. |
| **Run** | One execution producing one version of a dataset, geometries set or product, with provenance. |
| **Main run** | The run that is the current version of an entity (`mainRunId`). |
| **Output** | `geometry_output`: one boundary feature of a geometries run. `product_output`: one value for a product run, indicator, time point and geometry output. |
| **Provenance** | The `<file>.provenance.json` written beside each data file and stored on the run record as `provenanceJson`. Includes the image tag, code commit URL and the step list (`workflowDag`). |
| **workflowDag** | Ordered list of CLI steps that produced a run. Collected from `/tmp/provenance-steps/step-NNNN.json` files that each `csdr` command writes. |
| **workflowDagSimple** | A short, hand-written summary (description, inputs, methods, outputs) passed as JSON to the provenance command and shown in the console. |
| **Version** | A dashed semver string in the storage path, e.g. `0-0-1`. Not a field; it is a prefix convention. |
| **Slug** | The short path name of a dataset, geometries set or product in storage, e.g. `gmw-v4`, `eez-v4`, `gmw-v4-eez`. |
| **STAC** | SpatioTemporal Asset Catalog. Items describe raster assets (COGs). |
| **STAC-GeoParquet** | A parquet file of STAC items; the toolkit's index format for raster datasets. `dataType: stac-geoparquet`. |
| **GeoParquet** | Parquet with a geometry column; the format for boundaries and vector datasets. |
| **COG** | Cloud Optimized GeoTIFF. |
| **PMTiles** | Single-file vector tile archive, read with HTTP range requests. Used for map display of boundaries and vector datasets. |
| **MVT** | Mapbox Vector Tiles. The API serves boundary tiles from PostGIS at `/api/v0/geometries-run/{id}/outputs/mvt/{z}/{x}/{y}`. |
| **IRSA** | IAM Roles for Service Accounts. How pods on EKS get AWS permissions without static keys. |
| **OIDC (GitHub)** | How GitHub Actions assumes an AWS role to push images, without stored keys. |
| **Karpenter** | Kubernetes node autoscaler used on the reference cluster; launches spot nodes on demand. |
| **Flux** | GitOps controller that applies the private manifests repo to the cluster. |
| **Argo Workflows** | Kubernetes workflow engine that runs the toolkit's steps as pods from `WorkflowTemplate`s. |
| **Argo Events** | Event-driven triggering for Argo; present in the reference deployment but effectively scaffolding (checked 2026-11). |
| **Tier** | One of the three deployment shapes: laptop, single VM, Kubernetes. |
| **Tenant, project overlay** | A project-specific deployment layered onto shared infrastructure: its own app instance, buckets, images and workflows. |
| **Workload key** | An API key issued for an unattended worker, scoped to an organisation, as opposed to a person's API key. |
| **Reference deployment** | The public deployment operated by the framework's maintainers, with a development instance at `https://data.dev.sd17.org`. |

## Related

- [data-model.md](data-model.md)
- [architecture.md](architecture.md)
