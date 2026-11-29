# Provenance today: written, stored, displayed

**Purpose.** Describe how provenance actually flows in a derived project deployment today, from
the `provenance.json` a writer produces, through the run record in the catalogue, to what a reader
sees in the console, in reports and in downstream applications. Record the gaps found, so that
any future provenance design extends what exists instead of adding a third format.
**Read this when** you are changing anything that writes a run, reading provenance from the API,
adding a provenance view, or designing the next provenance model.

**Status: draft for review by the platform maintainer.** Facts were checked read-only on
2026-11-29 against a derived project deployment (app fork based on
`csdr-cloud-spatial-app@580f2c2`, v0.3.3) and its catalogue API. Statements marked
*Inferred* were not confirmed in code or data.

## Summary

1. **One record, many writers.** Every result in the catalogue is a run (`dataset-run`,
   `geometries-run`, `product-run`) with the same provenance columns. In a derived deployment the
   toolkit is only one of six writers. The others are reviewed data imports, metadata-only source
   acquisition, registration of values computed elsewhere, bulk import of a pre-computed bundle,
   and the app's own derived-indicator computation.
2. **`provenanceJson` is the real record, and it has no schema.** The toolkit's fields
   ([processing-toolkit.md §7](../10-components/processing-toolkit.md#7-provenance-json)) are a
   common core only for toolkit runs. Each other writer stores its own keys.
3. **The file is optional.** Toolkit runs write `provenance.json` to the bucket. Other writers may
   or may not, and when they do, the file is not always beside the data file.
4. **The console shows the step list and the plain-language summary, not the record.**
   `workflowDag` and `workflowDagSimple` are rendered; `provenanceJson`, `provenanceUrl`,
   `imageTag`, `imageCode` and run `metadata` are not.
5. **STAC is an input format, not yet a provenance link.** Raster datasets are indexed as
   STAC-GeoParquet, but neither the run record nor the STAC items point at each other.

## The flow in one picture

```mermaid
flowchart LR
  subgraph Write
    TK[Toolkit steps<br/>step-NNNN.json] --> PS[provenance step]
    OW[Other writers<br/>imports, registration,<br/>derived computation]
  end
  subgraph Store
    F[(provenance.json<br/>in the bucket)]
    R[(Run record<br/>provenanceJson, workflowDag,<br/>workflowDagSimple, imageTag,<br/>imageCode, metadata)]
  end
  subgraph Read
    API[GET /api/v0/*-run/:id]
    UI[Console Lineage tab<br/>Simple, Technical, Dependencies]
    REP[Reports: sources list;<br/>captured tables keep run ids]
    APP[Downstream apps<br/>pin run ids]
  end
  PS -->|writes| F
  PS -->|POST run| R
  OW -->|create run| R
  OW -.->|sometimes| F
  R --> API
  API --> UI
  API --> REP
  API --> APP
  F -.->|not fetched by the app| UI
```

## 1. Written: who creates a run record

| Writer | `imageTag` / `imageCode` | `workflowDag` | Provenance file | What `provenanceJson` holds |
|---|---|---|---|---|
| Toolkit (Argo or a queue worker) | Set: image digest and code commit URL | Toolkit steps, each with `source.github` | Written by `csdr provenance ...` | The toolkit fields, plus any keys a project fork passes through (checksums, evidence class, spatial scope) |
| Metadata-only source acquisition (STAC) | Not set; a toolkit version may be recorded inside `provenanceJson` | Steps such as capture, index, accept, without `source` links | `provenanceUrl` points at an import manifest beside the index | Source request, custodian, licence, reviewer, item and page counts, checksums of the captured metadata and of the index |
| Reviewed import of submitted values | Not set | Validate and import steps, without `source` links | None | Submission ID, submitter and reviewer IDs, review note, input checksum, evidence class and caveat |
| Registration of values computed elsewhere | Not set | Empty | Written at the run prefix with a mapping artefact | A method receipt (operation, row and value counts, source and product checksums), the original preparation statement, and a statement that values and dates are unchanged |
| Bulk import of a pre-computed bundle | Not set | Empty | None, or `provenanceUrl` points at a bundle catalogue file | A note, the bundle version, build time and source file names |
| App derived-indicator computation | Not set on the run; the app image and commit are recorded inside `provenanceJson.execution` | Empty | None | Expression, inputs, method, limitations and missing inputs |

How the toolkit path works is unchanged from the public description:
[processing-toolkit.md §5.5, §7, §9](../10-components/processing-toolkit.md#55-provenance-writes-files-and-registers-in-the-app).
The other writers are server routes and workers in the project fork. They create runs through the
same tables, so the console renders them without change. This was a deliberate fork boundary
(see [new-project-deployment.md §2b](../20-deployment/new-project-deployment.md#2b-forking-the-app)).

**What the mix looked like.** At the time of checking, the deployment had 57 products. Of their
main runs, 2 carried toolkit image and code identity and a step list. 42 recorded values computed
outside the platform (bulk-imported or registered). The rest were reviewed imports, in-app
derived computations and other single-purpose writers. No main run had been created in the week before the check.
So most results could be traced to a source file and a method statement, but not to a recorded
command.

## 2. Stored: where provenance lives

| Store | Holds | Notes |
|---|---|---|
| Run columns | `imageTag`, `imageCode`, `dataUrl`, `provenanceUrl`, `workflowDag`, `workflowDagSimple`, `metadata`, input run IDs | Same columns for every writer. See [data-model.md](../00-overview/data-model.md#run-record-fields) |
| `provenanceJson` | The full record, stored verbatim | For toolkit runs it is the database form of the file (keys renamed, see [examples/provenance](../../examples/provenance/README.md#file-form-and-database-form)). For other writers it is the only record |
| `metadata` | Free JSON. The fork uses it for server-owned keys such as access decisions, review state and import IDs | Returned by the API, not rendered. A fork can reserve keys and reject them on create, as the derived project did |
| Bucket file | `provenance.json` | In a private project bucket the `provenanceUrl` is an `s3://<private-bucket>/...` URL. The browser cannot fetch it and it is not public |

Known issue: the file name convention differs between writers. Toolkit runs in the public
deployment write `<data file>.provenance.json` beside the data
([data-model.md, storage layout](../00-overview/data-model.md#storage-layout)). The derived
deployment's toolkit and registration runs write `provenance.json` at the run prefix, and its
source imports point `provenanceUrl` at an import `manifest.json`. Readers must take `provenanceUrl` from the run, never
construct it.

## 3. Displayed: what a reader sees

| Surface | Shows | Does not show |
|---|---|---|
| Console run page, **Lineage → Simple** | `workflowDagSimple`: description, inputs (linked when they carry a `run_id`), methods, outputs, indicators | Anything in `provenanceJson` |
| Console run page, **Lineage → Technical** | `workflowDag`: label, order, completion time, command, inputs, outputs, link to source code | Nothing for runs without steps (most non-toolkit runs) |
| Console run page, **Lineage → Dependencies** | Links to the dataset run and geometries run a product run used | |
| Console run page, Overview | Name, dates, output count | `imageTag`, `imageCode`, `provenanceUrl`, evidence class, caveats |
| Reports | A sources section listing products, datasets and boundaries (`apps/server/src/lib/report-sources.ts`) | Run-level provenance |
| Captured account tables (fork) | Exact values with their source run IDs and an evidence digest, frozen in the report | |
| Downstream and bundled apps | Whatever they choose. The derived project's apps receive run identities through a versioned release manifest and resolve numbers through the API | |

The console code is unchanged from upstream in this respect
(`csdr-cloud-spatial-app/apps/web/components/workflow-dag-chart.tsx`,
`simple-workflow-dag-chart.tsx`; the fork only changed layout). See also
[web-app.md §8](../10-components/web-app.md#8-provenance-display-today-and-workflow-templates).

**Consequence.** For a pre-computed or registered result, the only provenance a console user
sees is the `workflowDagSimple` text. Its quality depends entirely on the writer. In the derived
deployment those texts are careful ("pre-computed by ...", "values and dates are unchanged"),
but nothing enforces that.

## 4. Links to STAC

| Link | Exists today? |
|---|---|
| Raster dataset run → STAC items | Yes. `dataType: stac-geoparquet`; `dataUrl` is a STAC-GeoParquet index of the items, whose assets are the COGs |
| Metadata-only acquisition → upstream STAC API | Yes, as text: the STAC API URL, collection and captured checksums are in `workflowDagSimple.inputs` and `provenanceJson`. Rasters are not downloaded |
| Product run → the STAC items it read | Indirect only, through `datasetRunId` → the index. Not item by item |
| STAC item → the run that indexed it | No |
| Run record as a STAC object | No. `provenance.json` is not a STAC Item or Collection |

*Inferred, for discussion:* the cheapest way to connect the two without a third format is to
treat the run's provenance as the record and add links, not to convert it. For example, a
`links` entry with `rel: "derived_from"` in items written by the toolkit, pointing at the dataset
run; and a `stac` object in `provenanceJson` (API URL, collection, item IDs or the index checksum)
for runs that read STAC.

## 5. Gaps, in order of effect on a reader

1. Most results in a derived deployment may be pre-computed. Their provenance is a statement, not
   a recorded chain. This should be visible in the console, not only in the summary text.
2. `provenanceJson`, image identity, evidence class and caveats are stored but not displayed.
   A read-only "Record" view of `provenanceJson` on the Lineage tab would close most of this
   (presentation only; see [publishing-workflows-with-provenance.md](publishing-workflows-with-provenance.md#app-change-presentation-only)).
3. No shared core schema for `provenanceJson` across writers. Agreeing a small required core
   (writer kind, inputs with run IDs, method statement, checksums, who and when, evidence class)
   would let every reader and every future signing step rely on the same fields.
4. Non-toolkit steps have no `source` link, so the Technical view cannot point at code.
5. File naming and location of `provenance.json` vary by writer.
6. No STAC link in either direction (section 4).

## 6. Questions for review

1. Should the required core in gap 3 live in the toolkit (`csdr/provenance.py`), in the app's
   run schema, or in this guide as a convention first?
2. Should registration of values computed elsewhere be a named writer kind in the toolkit, so
   every project records it the same way?
3. Is the `rel: "derived_from"` approach in section 4 acceptable, or should STAC links wait for
   the planned generic ingestion workflow?

## Related

- [../00-overview/data-model.md](../00-overview/data-model.md)
- [../10-components/processing-toolkit.md](../10-components/processing-toolkit.md)
- [../10-components/web-app.md](../10-components/web-app.md)
- [publishing-workflows-with-provenance.md](publishing-workflows-with-provenance.md)
- [generic-data-ingestion.md](generic-data-ingestion.md)
- [../../examples/provenance/README.md](../../examples/provenance/README.md)
- [../50-downstream/building-on-the-api.md](../50-downstream/building-on-the-api.md)
