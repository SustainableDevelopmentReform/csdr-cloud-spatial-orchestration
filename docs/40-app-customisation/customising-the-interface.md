# Customising the interface of a fork

**Purpose:** Change branding, theme, navigation, pages, maps and charts in a fork of
`csdr-cloud-spatial-app` without breaking the API contract, the toolkit integration or data
loading, and keep the fork cheap to rebase.

**Read this when:** you are starting a fork for a project or organization, planning a UI change in
an existing fork, or deciding whether a change belongs upstream.

Checked 2026-11 against `csdr-cloud-spatial-app@580f2c2` (v0.3.3). Paths are relative to the root
of `csdr-cloud-spatial-app`.

---

## 1. Contract versus presentation

Everything a client, the toolkit, stored JSON or the database depends on is **contract**. Change it
only additively, and preferably upstream. Everything else is **presentation** and is yours.

### Contract (keep identical, or change only additively)

| Area | Files | Why |
|---|---|---|
| Request/response schemas | `packages/schemas/src/crud.ts` (incl. run create schemas the toolkit posts), `report-content.ts`, `geojson.ts`, `derived-expression.ts`, `audit-log.ts` | Shapes of every endpoint; see [API and data contract](api-and-data-contract.md). |
| Persisted chart JSON | `packages/plot/src/chart-schemas.ts`, `packages/plot/src/chart-definitions/*.schema.ts` | Stored inside reports and dashboards; `docs/chart-development.md` calls `schema` the compatibility boundary. |
| Routes | `apps/server/src/routes/*.ts` | URLs, status codes, envelope. |
| App wiring | `apps/server/src/app.ts` | `/api/v0` base, headers, CORS, OpenAPI security scheme. |
| Auth | `apps/server/src/lib/auth/*` | Roles, header names (`x-api-key`, `x-sdf-active-organization-id`), MFA rules. |
| URL validation | `apps/server/src/lib/url-security.ts` | `PMTILES_ALLOWED_ORIGINS` and `s3://` resolution. |
| Database | `apps/server/src/schemas/db.ts`, `apps/server/drizzle/*.sql`, `apps/server/drizzle/meta/_journal.json` | Forward-only migrations shared with upstream (`docs/database.md`). |

### Presentation (safe to change)

| Area | Files |
|---|---|
| Branding (web) | `apps/web/app/layout.tsx` (title, favicon), `apps/web/app/page.tsx` (landing page; also carries a site-verification `meta` tag you should remove or replace), `apps/web/app/_components/auth-page-shell.tsx`, `apps/web/app/console/_components/console-sidebar-organization-menu.tsx` (logo path, `appName`, `appSubtitle`), `apps/web/app/console/_components/two-factor-dialog.tsx`, `apps/web/public/` (`favicon.*`, `bg.png`, `branding/`) |
| Branding (server) | `apps/server/src/emails/**` (email templates), Better Auth `appName` and twoFactor `issuer` in `apps/server/src/lib/auth/better-auth-config.ts`, OpenAPI `info.title` in `apps/server/src/app.ts` |
| Theme tokens | `packages/ui/src/globals.css` (`:root` / `.dark` HSL variables, sidebar variables), `packages/ui/tailwind.config.cjs` (re-exported by `apps/web/tailwind.config.ts`); console background set inline in `apps/web/app/console/layout.tsx` |
| Navigation | `navGroups` in `apps/web/app/console/_components/console-shell.tsx`; route helpers in `apps/web/lib/paths.ts`; home quick actions in `apps/web/app/console/page.tsx` |
| Pages and components | `apps/web/app/console/<feature>/{page,client,_hooks,_components}`, `apps/web/components/*` (DAG charts, forms, tables), `packages/ui/src/components/ui/*` (shadcn primitives), Tiptap editor pieces |
| Maps | Basemap via `MAP_STYLE_URL`; the dataset map hard-codes its style in `apps/web/app/console/dataset/_components/dataset-run-map.tsx` (fix it to read `config.mapStyleUrl`); the three `s3://` helpers (§6) |
| Charts | New chart types inside `packages/plot` only, following `docs/chart-development.md`; palettes in `docs/requirements/charting.md` |

Notes:

- Changing the twoFactor `issuer` changes the label shown in authenticator apps for new
  enrolments (inferred; existing enrolments keep their label).
- Many components use hard-coded Tailwind neutral/stone classes rather than tokens (e.g.
  `console-shell.tsx`), so a theme change via tokens alone is partial. Replace classes with tokens
  in the files you touch and upstream the replacement.

## 2. Build the whole monorepo

The web app imports the server's route **types** (`apps/web/utils/api-client.ts` imports
`ApiRoutesType` from `@repo/server/app`). Web and server are compiled together and shipped as one
single-file image. Do not pair a forked web build with an upstream server image or vice versa.
Build and publish the fork's own image from `docker/single-file.Dockerfile`.

## 3. Low-conflict fork pattern

1. Mirror or fork the upstream repository. Add `upstream` as a remote.
2. Put fork-specific UI in **new files** (e.g. `apps/web/fork/` or `apps/web/components/fork/`)
   and import them from a small number of touch points: the root layout, `console-shell.tsx`, and
   the run pages.
3. Read fields the API already returns (`provenanceJson`, run `metadata`, `workflowDag`,
   `workflowDagSimple`, `mapConfig`, `dataset.style`) instead of adding API fields.
4. Rebase (or merge) onto upstream **release tags**, not arbitrary `main` commits. Re-run CI after
   each rebase.
5. Keep a short `FORK.md` (in the fork) listing every touch point and why, so a rebase conflict
   can be resolved mechanically.

### Brand or profile configuration selected by environment

Put all fork- or tenant-specific presentation in **one typed configuration object** and select it
with an environment variable. Do not scatter conditions on specific organization, user or
resource ids through components.

Lesson from a derived project: id-equality checks (`if (org.id === '...')`) spread across pages
caused rebase conflicts in many upstream files, behaved differently in each environment because
ids differ between databases, and hid tenant behaviour from reviewers. A single profile object
selected by env avoided all three.

Sketch (presentation only; names are suggestions):

```ts
// apps/web/fork/brand-profiles.ts
export type BrandProfile = {
  appName: string
  appSubtitle?: string
  logoPath: string
  faviconPath: string
  navHidden?: string[]          // navGroups item keys to hide
  features: { workflowTemplateViewer: boolean }
}

export const brandProfiles: Record<string, BrandProfile> = {
  default: {
    appName: 'Spatial Data Framework',
    logoPath: '/branding/<default-logo>.webp',
    faviconPath: '/favicon.svg',
    features: { workflowTemplateViewer: false },
  },
  '<proj>': {
    appName: '<Project display name>',
    logoPath: '/branding/<proj>-logo.svg',
    faviconPath: '/branding/<proj>-favicon.svg',
    features: { workflowTemplateViewer: true },
  },
}
```

To select it at runtime:

1. Add `APP_BRAND_PROFILE` (default `default`) to `apps/web/env.ts`.
2. Pass the resolved profile through the existing `ConfigContext`
   (`apps/web/components/providers.tsx`). The root layout is `force-dynamic`, so env is read at
   request time and one image serves every profile.
3. Read the profile with `useConfig()` (exported from `apps/web/components/providers.tsx`) in the touch points instead of literals.
4. For server-side strings (emails, OpenAPI title) add the same variable to
   `apps/server/src/env.ts` and read it in the few files listed in §1.

### Feature flags

- Every fork feature is behind a flag that **defaults to off**, so the fork with no extra env
  behaves like upstream. This also makes the feature upstreamable as-is.
- Flags live in the profile object or as env vars parsed in `env.ts` (`'true'` → `true`, like the
  existing boolean variables).
- Never gate contract behaviour (request validation, auth, routes) on a presentation flag.

## 4. Database changes

Prefer none. If a fork needs storage:

| Need | Approach |
|---|---|
| Extra per-run display data | Put it in run `metadata` (jsonb) or `provenanceJson`. No migration. |
| Extra per-resource display data | Upstream a generic jsonb column, or keep fork data in its own table (below). |
| New shared concept | Upstream it: schema, migration, route and tests. |
| Fork-only tables | Separate Postgres schema and separate migration folder (below). |

Rules:

1. **Additive only**: new tables, new nullable columns, new indexes. Never rename, drop or retype
   upstream columns. Migrations must stay compatible with the previous release.
2. **Migration-numbering collision hazard.** Drizzle generates sequential files
   (`apps/server/drizzle/0042_<name>.sql`) and appends to `drizzle/meta/_journal.json`. A fork
   migration `0042` will collide with upstream's next `0042` on rebase. Drizzle's migrator also
   decides what to apply by comparing journal timestamps with the last applied migration (inferred
   from `drizzle-orm` 0.45 migrator behaviour; verify against the installed version), so an
   upstream migration generated **earlier** than a fork migration that is already applied can be
   silently skipped.
3. Recommendation: upstream shared tables so there is one migration sequence. For fork-only
   tables, namespace them: a dedicated Postgres schema (e.g. `<proj>_ext`), a separate
   `drizzle.config` with its own `out` folder and migrations table, and a separate migrate
   command run after the upstream one. Do not add files to `apps/server/drizzle/`.

## 5. Versioning and publishing a fork

| Rule | Detail |
|---|---|
| One version everywhere | Root and every workspace `package.json` share one SemVer (`docs/release.md`). |
| Write it | `pnpm run version:packages -- 0.3.3-fork.1` (`scripts/sync-package-versions.mjs`) |
| Check it | `pnpm run version:packages:check -- 0.3.3-fork.1`; `pnpm run ci` also runs the check, then lint, typecheck, unit tests and build. |
| Pre-release suffix | Allowed by the SemVer regex in the script and the publish workflow: `vX.Y.Z-<fork>.N`, e.g. `v0.3.3-fork.1`. Base it on the upstream version you rebased onto. |
| Tag | Git tag `v<version>` must equal the `package.json` version, or the publish workflow fails. |
| Publish workflow | `.github/workflows/build-docker.yaml` hard-codes the upstream OIDC role (`AWS_ROLE_TO_ASSUME`) and region, and reads `vars.AWS_ECR_REPO`. Replace them with your own role (`arn:aws:iam::<account-id>:role/<role>`), `<region>`, and set the `AWS_ECR_REPO` repository variable. |
| Inherited workflows | A mirrored repository starts running upstream workflows. Disable the publish workflow until it is configured: `gh workflow disable "Publish Docker Image" -R <org>/<fork-repo>`. Keep `CI` enabled. |
| Images | Immutable tags only (`vX.Y.Z-fork.N`, `sha-<12>`); no `latest`. Deploy by tag. |

## 6. What to upstream and what to keep

| Upstream (benefits every deployment) | Keep in the fork |
|---|---|
| Bug fixes, especially the known issues in [Web app §11](../10-components/web-app.md#11-known-issues-checked-2026-11-csdr-cloud-spatial-app580f2c2) | Logo, names, colours, landing page copy |
| Provenance / workflow-template viewer on the Lineage tab | Tenant-specific navigation and quick actions |
| Centralised, configurable `s3://` → HTTPS resolver (e.g. for CDNs or regional endpoints) | Project-specific pages that only read existing API fields |
| Reading `MAP_STYLE_URL` in the dataset map | Profile values for your project |
| Token-based theming replacing hard-coded classes | |
| Any new column, route, schema field or chart type | |
| Brand-profile mechanism itself (generic) | |

## 7. Checklist

1. [ ] No file under `packages/schemas`, `packages/plot/src/*schema*`, `apps/server/src/routes`,
       `apps/server/src/app.ts`, `apps/server/src/lib/auth`, `apps/server/src/lib/url-security.ts`
       or `apps/server/drizzle` changed, except additive changes you plan to upstream.
2. [ ] Fork UI lives in new files; touch points listed in `FORK.md`.
3. [ ] Tenant differences come from one profile object selected by env; no id-equality checks.
4. [ ] New features are flagged and default off.
5. [ ] Hard-coded basemap in `dataset-run-map.tsx` replaced or noted.
6. [ ] Site-verification meta tag in `apps/web/app/page.tsx` removed or replaced.
7. [ ] All `package.json` versions equal; tag matches; `pnpm run ci` passes.
8. [ ] Publish workflow points at your own OIDC role and ECR repository; inherited publish
       workflow disabled until then.
9. [ ] Compatibility tests in [API and data contract §10](api-and-data-contract.md#10-compatibility-tests)
       pass against the fork.
10. [ ] A run registered by the toolkit renders (map, Explore table, Lineage) on the fork:
        [Connecting the app to data §10](../20-deployment/connecting-the-app-to-data.md#10-verification-checklist).

## Related

- [Web app](../10-components/web-app.md)
- [API and data contract](api-and-data-contract.md)
- [Connecting the app to data](../20-deployment/connecting-the-app-to-data.md)
- [Publishing workflows with provenance](../30-processing/publishing-workflows-with-provenance.md)
- [New project deployment](../20-deployment/new-project-deployment.md)
- [Building on the API](../50-downstream/building-on-the-api.md)
