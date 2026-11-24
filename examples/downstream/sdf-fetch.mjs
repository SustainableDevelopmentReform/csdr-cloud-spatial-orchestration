// Minimal, dependency-free helper for the Spatial Data Framework (SDF) REST API.
// Node 20+ (global fetch, AbortSignal.timeout). Server-side use: never ship an API key to a browser.
//
// Environment:
//   SDF_BASE_URL                 deployment origin, default https://data.dev.sd17.org (reference deployment)
//   SDF_API_KEY                  optional, sent as x-api-key
//   SDF_ACTIVE_ORGANIZATION_ID   optional, sent as x-sdf-active-organization-id
//
// Library use:
//   import { createSdfClient } from './sdf-fetch.mjs'
//   const sdf = createSdfClient()
//   for await (const product of sdf.iterProducts()) console.log(product.id, product.name)
//
// Script use:
//   node examples/downstream/sdf-fetch.mjs --demo [--product <product-id>]

import { createHash } from 'node:crypto'
import { pathToFileURL } from 'node:url'

export const DEFAULT_BASE_URL = 'https://data.dev.sd17.org'
const API_PREFIX = '/api/v0'
const RETRYABLE = new Set([408, 429, 500, 502, 503, 504])

export class SdfError extends Error {
  constructor(status, message, { description, issues, url } = {}) {
    super(`HTTP ${status ?? '-'} ${message}${description ? ` (${description})` : ''}${issues?.length ? ` issues=${JSON.stringify(issues)}` : ''} [${url ?? ''}]`)
    this.name = 'SdfError'
    this.status = status
    this.description = description
    this.issues = issues ?? []
    this.url = url
  }
}

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms))

function retryAfterMs(value) {
  if (!value) return undefined
  if (/^\d+$/.test(value.trim())) return Number(value) * 1000
  const when = Date.parse(value)
  return Number.isNaN(when) ? undefined : Math.max(0, when - Date.now())
}

function toList(value) {
  if (value === undefined || value === null) return []
  return Array.isArray(value) ? value : [value]
}

async function errorFromResponse(response, url) {
  const text = await response.text()
  try {
    const body = JSON.parse(text)
    return new SdfError(response.status, String(body.message ?? ''), {
      description: body.description ?? undefined,
      issues: body.data?.issues,
      url,
    })
  } catch {
    return new SdfError(response.status, text.slice(0, 200), { url })
  }
}

export function createSdfClient({
  baseUrl = process.env.SDF_BASE_URL?.trim() || DEFAULT_BASE_URL,
  apiKey = process.env.SDF_API_KEY?.trim() || undefined,
  organizationId = process.env.SDF_ACTIVE_ORGANIZATION_ID?.trim() || undefined,
  timeoutMs = 60_000,
  maxAttempts = 4,
  retryBudgetMs = 30_000,
} = {}) {
  baseUrl = baseUrl.replace(/\/+$/, '')

  function buildUrl(path, params = {}) {
    const url = new URL(`${baseUrl}${API_PREFIX}${path}`)
    for (const [key, value] of Object.entries(params)) {
      // Arrays become repeated keys: indicatorId=a&indicatorId=b
      for (const item of toList(value)) url.searchParams.append(key, String(item))
    }
    return url.toString()
  }

  function headers(accept) {
    const h = { Accept: accept, 'User-Agent': 'sdf-fetch-example/0.1' }
    if (apiKey) h['x-api-key'] = apiKey
    if (organizationId) h['x-sdf-active-organization-id'] = organizationId
    return h
  }

  async function request(path, params, accept) {
    const url = buildUrl(path, params)
    const started = Date.now()
    for (let attempt = 1; ; attempt += 1) {
      let lastError
      let waitMs
      try {
        const response = await fetch(url, { headers: headers(accept), signal: AbortSignal.timeout(timeoutMs) })
        if (response.ok) return response
        if (!RETRYABLE.has(response.status)) throw await errorFromResponse(response, url)
        waitMs = retryAfterMs(response.headers.get('retry-after'))
        lastError = await errorFromResponse(response, url)
      } catch (error) {
        if (error instanceof SdfError) throw error
        lastError = new SdfError(undefined, `network error: ${error.message}`, { url })
      }
      // Exponential backoff with full jitter, capped; Retry-After wins when present.
      const delay = waitMs ?? Math.random() * Math.min(8_000, 500 * 2 ** (attempt - 1))
      if (attempt >= maxAttempts || Date.now() - started + delay > retryBudgetMs) throw lastError
      await sleep(delay)
    }
  }

  /** GET a JSON endpoint and return the envelope's `data` member. */
  async function get(path, params) {
    const body = await (await request(path, params, 'application/json')).json()
    if (!body || typeof body !== 'object' || !('data' in body)) {
      throw new SdfError(undefined, 'response is not a {statusCode, message, data} envelope', { url: path })
    }
    return body.data
  }

  async function getBytes(path, params, accept = '*/*') {
    return new Uint8Array(await (await request(path, params, accept)).arrayBuffer())
  }

  /**
   * Yield every item of a paginated list. The default order (createdAt desc) is not unique for
   * bulk-inserted rows, so sort by name unless told otherwise, drop repeats, and check totalCount.
   */
  async function* iterPages(path, params = {}, size = 100) {
    const query = { sort: 'name', order: 'asc', ...params }
    const seen = new Set()
    let total = 0
    for (let page = 1; ; page += 1) {
      const data = await get(path, { ...query, page, size })
      total = Number(data.totalCount ?? 0)
      for (const item of data.data) {
        if (seen.has(item.id)) continue
        seen.add(item.id)
        yield item
      }
      if (page >= Number(data.pageCount ?? 0)) break
    }
    if (seen.size !== total) {
      throw new SdfError(undefined, `pagination returned ${seen.size} unique items but totalCount is ${total}`, { url: path })
    }
  }

  const enc = encodeURIComponent

  return {
    baseUrl,
    hasApiKey: Boolean(apiKey),
    get,
    getBytes,
    iterPages,

    /** Filters: datasetId, geometriesId, indicatorId, productIds, search, hasRun, ... */
    iterProducts: (filters = {}) => iterPages('/product', filters),

    getProduct: (productId) => get(`/product/${enc(productId)}`),

    /** Compact, citable summary of a product's current (main) run. */
    async resolveMainRun(productId) {
      const product = await get(`/product/${enc(productId)}`)
      const run = product.mainRun
      if (!product.mainRunId || !run) throw new SdfError(undefined, `product ${productId} has no main run`)
      const provenance = run.provenanceJson ?? {}
      const geometriesRun = run.geometriesRun ?? {}
      if (provenance.geometriesRunId && provenance.geometriesRunId !== geometriesRun.id) {
        throw new SdfError(undefined, `product ${productId}: provenance geometriesRunId disagrees with mainRun.geometriesRun.id`)
      }
      const summary = run.outputSummary ?? {}
      return {
        productId: product.id,
        productName: product.name,
        visibility: product.visibility,
        productRunId: run.id,
        datasetRunId: run.datasetRun?.id,
        geometriesId: product.geometries?.id,
        geometriesRunId: geometriesRun.id,
        timePoints: summary.timePoints ?? [],
        outputCount: summary.outputCount,
        indicators: (summary.indicators ?? []).map((i) => ({ id: i.indicator?.id, name: i.indicator?.name, unit: i.indicator?.unit })),
        dataUrl: run.dataUrl,
        provenanceUrl: run.provenanceUrl,
        imageTag: run.imageTag,
        imageCode: run.imageCode,
        workflowDag: run.workflowDag ?? provenance.workflowDag,
        consolePath: `/console/product/run/${run.id}`,
      }
    },

    /** Flat, unpaginated values. Filter server-side: unfiltered exports can be large. */
    async exportProductOutputs(productRunId, { indicatorId, geometryOutputId, timePoint } = {}) {
      const data = await get(`/product-run/${enc(productRunId)}/outputs/export`, { indicatorId, geometryOutputId, timePoint })
      return data.data
    },

    /** Attributes only (id, name, properties); no geometry. Paginated. */
    iterGeometryOutputs: (geometriesRunId, { size = 100, ...filters } = {}) =>
      iterPages(`/geometries-run/${enc(geometriesRunId)}/outputs`, filters, size),

    /** Unpaginated [{id, name, properties, geometry}] with GeoJSON geometry. */
    async exportGeometries(geometriesRunId, geometryOutputIds) {
      const data = await get(`/geometries-run/${enc(geometriesRunId)}/outputs/export`, { geometryOutputIds })
      return data.data
    },

    /** One Mapbox Vector Tile (binary). */
    geometryTile: (geometriesRunId, z, x, y) =>
      getBytes(`/geometries-run/${enc(geometriesRunId)}/outputs/mvt/${z}/${x}/${y}`, {}, 'application/vnd.mapbox-vector-tile'),

    async listIndicators(type = 'all') {
      const out = []
      for await (const indicator of iterPages('/indicator', { type })) out.push(indicator)
      return out
    },
  }
}

/** Stable short hash of the (productId, mainRunId) set. Changes when any main run moves. */
export function runFingerprint(products) {
  const basis = products.map((p) => `${p.id}:${p.mainRunId}`).sort().join('|')
  return createHash('sha256').update(basis).digest('hex').slice(0, 24)
}

/** s3://bucket/key -> https://bucket.s3.amazonaws.com/key (works for public-read buckets). */
export function s3ToHttps(s3Url) {
  const match = /^s3:\/\/([^/]+)(\/.*)?$/.exec(s3Url ?? '')
  return match ? `https://${match[1]}.s3.amazonaws.com${match[2] ?? '/'}` : s3Url
}

async function demo(productId) {
  const sdf = createSdfClient()
  console.log(`Base URL: ${sdf.baseUrl}  (API key: ${sdf.hasApiKey ? 'set' : 'not set, anonymous'})`)
  const products = []
  for await (const p of sdf.iterProducts()) products.push(p)
  console.log(`\nProducts readable by this caller: ${products.length}`)
  for (const p of products) console.log(`  ${p.id}  ${String(p.visibility).padEnd(8)} mainRun=${p.mainRunId}  ${p.name}`)
  if (products.length === 0) {
    console.log('No products. Anonymous callers only see `global` products, and only if the deployment allows anonymous access.')
    return 1
  }
  console.log(`\nRun fingerprint of this product set: ${runFingerprint(products)}`)

  const summary = await sdf.resolveMainRun(productId ?? products[0].id)
  console.log(`\nMain run of ${summary.productName}:`)
  for (const key of ['productId', 'productRunId', 'datasetRunId', 'geometriesRunId', 'outputCount', 'timePoints', 'dataUrl', 'provenanceUrl', 'imageCode']) {
    console.log(`  ${key.padEnd(16)} ${Array.isArray(summary[key]) ? summary[key].join(', ') : summary[key]}`)
  }
  console.log(`  ${'indicators'.padEnd(16)} ${summary.indicators.map((i) => `${i.id} (${i.unit})`).join(', ')}`)
  console.log(`  ${'workflowDag'.padEnd(16)} ${(summary.workflowDag ?? []).length} step(s)`)
  console.log(`  ${'console'.padEnd(16)} ${sdf.baseUrl}${summary.consolePath}`)

  const first = (await sdf.iterGeometryOutputs(summary.geometriesRunId, { size: 1 }).next()).value
  if (first && summary.indicators.length) {
    const indicatorId = summary.indicators[0].id
    const rows = await sdf.exportProductOutputs(summary.productRunId, { indicatorId, geometryOutputId: first.id })
    console.log(`\nValues for '${first.name}' (${first.id}), indicator ${indicatorId}:`)
    for (const row of rows.sort((a, b) => a.timePoint.localeCompare(b.timePoint))) console.log(`  ${row.timePoint.slice(0, 10)}  ${row.value}`)
  }
  return 0
}

if (import.meta.url === pathToFileURL(process.argv[1] ?? '').href) {
  const args = process.argv.slice(2)
  if (!args.includes('--demo')) {
    console.log('usage: node sdf-fetch.mjs --demo [--product <product-id>]')
    process.exit(0)
  }
  const i = args.indexOf('--product')
  demo(i >= 0 ? args[i + 1] : undefined)
    .then((code) => process.exit(code))
    .catch((error) => {
      console.error(`error: ${error.message}`)
      if (error.status === 403 || error.status === 404) {
        console.error("hint: 404 means missing or not readable by this caller (private resource); 403 'Anonymous public access is disabled' means the deployment requires a key.")
      }
      process.exit(2)
    })
}
