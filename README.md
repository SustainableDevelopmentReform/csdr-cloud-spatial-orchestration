# CSDR Cloud Spatial: orchestration guide

This repository explains how the **CSDR Cloud Spatial** framework (also called the **Spatial Data
Framework** or **Data engine**) fits together, how to run it, how to deploy it, and how to build on it. It is the map;
the code lives in the repositories below.

The framework turns geospatial source data into **indicator values per boundary per time point**,
keeps a full record of how each value was produced, and serves everything through a web console and
an open REST API. It was built by the UNSW Centre for Sustainable Development Reform with
Auspatious, and it is open source.

## What is in the framework

| Part | Repository | What it does |
|---|---|---|
| Processing toolkit | [csdr-cloud-spatial](https://github.com/SustainableDevelopmentReform/csdr-cloud-spatial) (public) | A Python command-line tool and container image. It fetches source data, converts it to cloud-native formats, computes indicators for each boundary, and records provenance. |
| Web application and API | [csdr-cloud-spatial-app](https://github.com/SustainableDevelopmentReform/csdr-cloud-spatial-app) (public) | The console people use to manage datasets, boundaries, products, indicators, reports and dashboards, and the API that other applications read. |
| Infrastructure | `csdr-cloud-spatial-terraform` (private) | Terraform for the AWS account: Kubernetes cluster, database, storage, registries, identities, DNS. This guide specifies it so you can build your own. |
| Cluster configuration | `csdr-cloud-spatial-flux` (private) | GitOps manifests for the cluster: the workflow engine (Argo), monitoring, and the templates that run the toolkit at scale. Also specified here so you can build your own. |

A public example of an application built on top: the
[Global Ocean Accounts Dashboard](https://github.com/SustainableDevelopmentReform/goap-oceaneez-accounts),
which reads the reference deployment's API.

## How it works, briefly

1. Someone creates a **dataset** (for example a global mangrove map), a set of **boundaries** (for
   example Exclusive Economic Zones) and a **product** that combines them, in the console.
2. The toolkit runs a short sequence of commands: fetch, convert, compute per boundary, consolidate,
   and finally a **provenance** step that writes a JSON record beside the data and registers the run
   with the app.
3. The app shows the result as maps, tables, charts, reports and dashboards, and serves it through
   the API. Each result links back to the exact code, container image and commands that made it.

The toolkit can run on a laptop, on a single virtual machine, or as thousands of parallel jobs on a
Kubernetes cluster. The result in the catalogue is the same either way. Choosing where to run
something is one of the main topics of this guide.

## Ways to use this guide

- **Try it on your machine**: run the app and the toolkit locally and register one run.
  See `docs/20-deployment/local-development.md`.
- **Deploy it for your team**: on one virtual machine, or on AWS with Kubernetes.
  See `docs/20-deployment/`.
- **Add your own data**: a new dataset, boundary set or indicator.
  See `docs/30-processing/adding-a-dataset.md`.
- **Make it your own**: a project deployment with its own branding, data and ingestion workflow.
  See `docs/20-deployment/new-project-deployment.md` and `docs/40-app-customisation/`.
- **Build something on top**: dashboards, accounts, analyses that read the API.
  See `docs/50-downstream/`.

## Cloud choice

The framework is deployed on AWS and this guide is written for AWS. Nothing in the application code
requires AWS; comparable services exist on Google Cloud and Azure, and a short note on translating
the architecture is in `docs/00-overview/cloud-portability.md`. The guide does not describe those
platforms in detail.

## Status

The processing toolkit and the web application are in active use. The current development cycle
is building a generic data ingestion workflow so that new sources (uploads in several formats,
online APIs, static downloads, STAC catalogues) can be added without new code. See
`docs/00-overview/status-and-roadmap.md`.

## Licence

MIT. See `LICENSE`. The toolkit is MIT licensed; the web application is Apache 2.0 licensed; see
their repositories.

---

**For agents and automated workers.** Stop reading here and open [`AGENTS.md`](AGENTS.md). It is
the index of everything in this repository, written for you, and it tells you where to start for
each kind of task.
