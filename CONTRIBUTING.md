# Contributing to the orchestration guide

This repository is documentation and examples only. It describes how the CSDR Cloud Spatial
framework (also called the Spatial Data Framework, SDF) is built, deployed and extended. It is
public. Everything in it must be safe to publish.

## Who the content is for

- `README.md` is for people. Keep it short and plain.
- `AGENTS.md` and everything under `docs/`, `examples/` are for agentic workers (and for engineers
  who want the detail). Be precise, imperative and complete. Prefer exact commands, exact file
  paths in the public repos, exact environment variable names and exact API paths over prose.

## Writing rules

1. Start every document with a `Purpose` line and a `Read this when` line, then the content, then
   a `Related` list of links.
2. Cite public repositories by path, e.g. `csdr-cloud-spatial/csdr/provenance.py`. Public repos
   are `csdr-cloud-spatial` (processing toolkit) and `csdr-cloud-spatial-app` (web app and API).
3. The infrastructure repositories (`csdr-cloud-spatial-terraform`, `csdr-cloud-spatial-flux`)
   are private. Describe them so they can be rebuilt. Do not quote their file contents verbatim
   unless the content is fully generic. Use the placeholders below for anything environment
   specific.
4. State the date and commit a fact was checked against when it may drift, e.g.
   "(checked 2026-11, `csdr-cloud-spatial@f6cda09`)". Mark known defects as `Known issue:`.
5. Say what is verified and what is inferred. Never present an inference as a fact.
6. Tables for reference material, numbered lists for procedures, short paragraphs for reasoning.
7. Diagrams are Mermaid in fenced blocks so they render on GitHub.
8. Do not duplicate content between documents. Link instead.

## Placeholders

| Placeholder | Meaning |
|---|---|
| `<org>` | GitHub organisation that owns the repositories |
| `<proj>` | short project or tenant code, e.g. `acme` |
| `<tenant>` | short code of a derived project on a shared platform, where `<proj>` is the platform's code (names read `<proj>-<tenant>-...`) |
| `<env>` | environment name, e.g. `dev`, `prod` |
| `<region>` | AWS region |
| `<account-id>` | AWS account ID |
| `<domain>` | parent DNS domain you control |
| `<app-host>` | public hostname of a web app instance |
| `<data-bucket>` | public-read S3 bucket holding processed data |
| `<api-key>` | an app API key |
| `<public-prefix>` | prefix inside the data bucket that is anonymously readable |
| `<private-bucket>` | private S3 bucket for a project |
| `<registry>` | container registry host, e.g. `<account-id>.dkr.ecr.<region>.amazonaws.com` |
| `<pinned-tag>` | an image tag or digest you have chosen to run |
| `<uuid>`, `<run-id>` | an entity ID or run ID from the app |
| `<namespace>` | Kubernetes namespace |
| `<ingress-class>` | ingress class name, `nginx` in the reference deployment |
| `<db-host>` | database host |
| `<ops-email>` | operations contact email (for ACME, alerts) |
| `<cdn-host>` | optional CDN hostname fronting the data bucket |

## What must never appear in this repository

- AWS account IDs, ARNs, VPC or subnet IDs, OIDC provider IDs, Cognito pool IDs.
- Private bucket names, private hostnames, Secrets Manager names, API keys, passwords, tokens.
- Anything that identifies a private client project: its name, code, client, datasets, place
  names, people, repository names, branch names, image digests, file names.
- People's names and email addresses. Attribute to roles ("the platform maintainer").
- Internal business documents, contracts or costs that are not already public.

The reference public deployment (`https://data.dev.sd17.org`) and the public data bucket named in
the public toolkit's `Makefile` are already public and may be cited as examples.

## Updating

Open a pull request. Describe which upstream change prompted the update and link the upstream
commit. Keep `AGENTS.md` in sync with the file tree: every document under `docs/` and every
example under `examples/` must be listed there with a one-line description.
