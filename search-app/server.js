'use strict';
// Backend of the Search demo app. Zero dependencies (Node 20+).
// - serves the static frontend (public/)
// - proxies requests to Elasticsearch: the API key never reaches the browser
// - logs every submitted search in wf-search-logs: this is the data the workflow
//   wf-search-zero-results-fix reads to find the terms with no results.

const http = require('node:http');
const fs = require('node:fs');
const path = require('node:path');

const env = process.env;
const ES_URL = (env.ES_URL || '').replace(/\/+$/, '');
const PRODUCTS = env.PRODUCTS_INDEX || 'wf-search-products';
const LOGS = env.LOGS_INDEX || 'wf-search-logs';
const SYN_SET = env.SYNONYMS_SET || 'wf-search-product-synonyms';
const LOG_PIPELINE = env.LOG_PIPELINE || 'wf-search-set-timestamp';
const PORT = Number(env.PORT || 8080);
const WORKFLOWS_URL = env.WORKFLOWS_URL || '';
const PUBLIC_DIR = path.join(__dirname, 'public');

// Same starting logs as lib/search.sh (seed_logs): [term, result_count, times]

if (!ES_URL) { console.error('ES_URL is not set'); process.exit(1); }

function authHeaders() {
  if (env.ES_API_KEY) return { Authorization: `ApiKey ${env.ES_API_KEY}` };
  return {};
}

async function es(method, p, body, ndjson = false) {
  const res = await fetch(ES_URL + p, {
    method,
    headers: { ...authHeaders(), 'Content-Type': ndjson ? 'application/x-ndjson' : 'application/json' },
    body: body === undefined ? undefined : (typeof body === 'string' ? body : JSON.stringify(body)),
    signal: AbortSignal.timeout(10000),
  });
  const text = await res.text();
  let json;
  try { json = text ? JSON.parse(text) : {}; } catch { json = { raw: text }; }
  if (!res.ok) {
    const err = new Error(`Elasticsearch ${method} ${p.split('?')[0]} -> HTTP ${res.status}`);
    err.status = res.status; err.detail = json;
    throw err;
  }
  return json;
}

const normalizeTerm = (q) => q.trim().toLowerCase().replace(/\s+/g, ' ');

// ---------- Search ----------
async function search({ q, category, size, log }) {
  const query = q
    ? { match: { name: { query: q, operator: 'and' } } }   // search_analyzer with synonyms (index created by ./demo.sh search setup)
    : { match_all: {} };
  const body = {
    size,
    track_total_hits: true,
    query,
    aggs: { categories: { terms: { field: 'category', size: 20 } } },
    sort: q ? ['_score', { price: 'asc' }] : [{ category: 'asc' }, { price: 'asc' }],
  };
  if (category) body.post_filter = { term: { category } };   // facets stay complete
  if (q) {
    body.highlight = {
      pre_tags: ['<mark>'], post_tags: ['</mark>'], encoder: 'html',
      fields: { name: { number_of_fragments: 0 } },
    };
  }
  const r = await es('POST', `/${PRODUCTS}/_search`, body);
  const total = typeof r.hits.total === 'object' ? r.hits.total.value : r.hits.total;
  let logged = false;
  if (log && q && !category) {            // only the "full" search is logged, not the filters
    try {
      await es('POST', `/${LOGS}/_doc?pipeline=${encodeURIComponent(LOG_PIPELINE)}`,
        { query_term: normalizeTerm(q), result_count: total });
      logged = true;
    } catch (e) { console.warn('search log not written:', e.message); }
  }
  return {
    query: q, category, total, took: r.took, logged,
    hits: r.hits.hits.map((h) => ({
      id: h._id, ...h._source,
      nameHtml: h.highlight && h.highlight.name ? h.highlight.name[0] : null,
    })),
    categories: (r.aggregations ? r.aggregations.categories.buckets : []).map((b) => ({ key: b.key, count: b.doc_count })),
  };
}

// ---------- "Behind the scenes": active synonyms and zero-result searches ----------
async function backstage() {
  const [syn, zero, count] = await Promise.allSettled([
    es('GET', `/_synonyms/${encodeURIComponent(SYN_SET)}?size=1000`),
    es('POST', `/${LOGS}/_search`, {
      size: 0,
      query: { bool: { filter: [{ term: { result_count: 0 } }, { range: { '@timestamp': { gte: 'now-24h' } } }] } },
      aggs: { terms: { terms: { field: 'query_term', size: 8 } } },
    }),
    es('GET', `/${PRODUCTS}/_count`),
  ]);
  const errors = [syn, zero, count].filter((x) => x.status === 'rejected').map((x) => x.reason.message);
  return {
    rules: syn.status === 'fulfilled' ? syn.value.synonyms_set.map((r) => ({ id: r.id, synonyms: r.synonyms })) : null,
    zeroTerms: zero.status === 'fulfilled' ? zero.value.aggregations.terms.buckets.map((b) => ({ term: b.key, count: b.doc_count })) : null,
    products: count.status === 'fulfilled' ? count.value.count : null,
    errors,
  };
}

// ---------- HTTP ----------
const TYPES = {
  '.html': 'text/html; charset=utf-8', '.css': 'text/css; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8', '.svg': 'image/svg+xml', '.ico': 'image/x-icon',
};

function send(res, status, payload, headers = {}) {
  const isJson = typeof payload !== 'string' && !Buffer.isBuffer(payload);
  res.writeHead(status, {
    'Content-Type': isJson ? 'application/json; charset=utf-8' : 'text/plain; charset=utf-8',
    'Cache-Control': 'no-store', ...headers,
  });
  res.end(isJson ? JSON.stringify(payload) : payload);
}

function serveStatic(req, res, pathname) {
  const rel = pathname === '/' ? '/index.html' : pathname;
  const file = path.normalize(path.join(PUBLIC_DIR, rel));
  if (!file.startsWith(PUBLIC_DIR + path.sep)) return send(res, 403, 'Forbidden');
  fs.readFile(file, (err, data) => {
    if (err) return send(res, 404, 'Not found');
    res.writeHead(200, { 'Content-Type': TYPES[path.extname(file)] || 'application/octet-stream', 'Cache-Control': 'no-cache' });
    res.end(data);
  });
}

const server = http.createServer(async (req, res) => {
  const url = new URL(req.url, 'http://localhost');
  try {
    if (url.pathname === '/healthz') return send(res, 200, 'ok');
    if (url.pathname === '/api/health') {
      const info = await es('GET', '/');
      return send(res, 200, { ok: true, cluster: info.cluster_name, version: info.version && info.version.number });
    }
    if (url.pathname === '/api/config') {
      return send(res, 200, { workflowsUrl: WORKFLOWS_URL, synonymsSet: SYN_SET, logsIndex: LOGS });
    }
    if (url.pathname === '/api/search' && req.method === 'GET') {
      const q = (url.searchParams.get('q') || '').trim().slice(0, 100);
      const category = (url.searchParams.get('category') || '').slice(0, 40);
      const size = Math.min(Math.max(Number(url.searchParams.get('size')) || 100, 1), 100);
      return send(res, 200, await search({ q, category, size, log: url.searchParams.get('log') === '1' }));
    }
    if (url.pathname === '/api/backstage' && req.method === 'GET') return send(res, 200, await backstage());
    if (req.method === 'GET') return serveStatic(req, res, url.pathname);
    return send(res, 405, 'Method not allowed');
  } catch (e) {
    console.error(e.message, e.detail ? JSON.stringify(e.detail).slice(0, 300) : '');
    return send(res, 502, { error: e.message, detail: e.detail || null });
  }
});

server.listen(PORT, () => console.log(`Search demo app on http://localhost:${PORT} (ES: ${ES_URL})`));
