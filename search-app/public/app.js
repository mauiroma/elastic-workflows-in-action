'use strict';

const $ = (id) => document.getElementById(id);
const els = {
  form: $('search-form'), q: $('q'), count: $('catalog-count'),
  title: $('results-title'), meta: $('results-meta'), note: $('synonym-note'),
  facets: $('facets'), empty: $('empty'), emptyTitle: $('empty-title'), emptyLog: $('empty-log'),
  grid: $('grid'), live: $('live'),
  zeroList: $('zero-list'), rulesList: $('rules-list'), setName: $('synonyms-set'),
  wfLink: $('workflows-link'), stageError: $('stage-error'),
};

// Actual item color -> swatch color
const SWATCH = {
  white: '#F1F1EC', black: '#1B1C1F', navy: '#1F2F4D', grey: '#9AA1A9', olive: '#6B7048', khaki: '#B6A57B',
  blue: '#3E6FA8', denim: '#34506F', red: '#A93A2E', green: '#3F6B52', brown: '#7A5638', beige: '#D8C9A9',
  sand: '#D3C19C', burgundy: '#6E2A35', yellow: '#E0B63A',
};
function inkFor(hex) {
  const [r, g, b] = [1, 3, 5].map((i) => parseInt(hex.slice(i, i + 2), 16));
  return (0.299 * r + 0.587 * g + 0.114 * b) > 150 ? '#14202E' : '#FFFFFF';
}

const state = { q: '', category: '', rules: null, knownRuleIds: null, newRuleIds: new Set(), zeroTerms: [] };
let searchSeq = 0;

async function getJSON(url, opts) {
  const res = await fetch(url, opts);
  const data = await res.json().catch(() => ({}));
  if (!res.ok) throw new Error(data.error || `HTTP ${res.status}`);
  return data;
}

// ---------- Search ----------
async function runSearch({ log = false, announce = '' } = {}) {
  const seq = ++searchSeq;
  const params = new URLSearchParams({ q: state.q, category: state.category });
  if (log) params.set('log', '1');
  let data;
  try {
    data = await getJSON(`/api/search?${params}`);
  } catch (e) {
    showStageError(`Search failed: ${e.message}`);
    return null;
  }
  if (seq !== searchSeq) return null;           // a more recent search has taken the place of this one
  renderResults(data);
  els.live.textContent = announce || (data.total === 0 ? `No results for ${state.q}` : `${data.total} items found`);
  if (log && data.logged) setTimeout(pollBackstage, 1300);   // the log becomes visible after the index refresh
  return data;
}

function renderResults(data) {
  const hasQuery = Boolean(data.query);
  els.title.textContent = hasQuery ? `Results for “${data.query}”` : 'Catalog';
  els.meta.textContent = data.total === 1 ? `1 item, ${data.took} ms` : `${data.total} items, ${data.took} ms`;

  // zero results
  const none = data.total === 0;
  document.querySelector('.results__head').hidden = none;   // with zero results the message below is enough
  els.empty.hidden = !none;
  if (none) {
    els.emptyTitle.textContent = hasQuery ? `No results for “${data.query}”` : 'The catalog is empty';
    els.emptyLog.hidden = !data.logged;
  }

  renderSynonymNote(data);
  renderFacets(data);
  els.grid.replaceChildren(...data.hits.map(renderCard));
}

// Results obtained only thanks to synonyms: no highlighted term matches the searched one
function renderSynonymNote(data) {
  els.note.hidden = true;
  const q = data.query.toLowerCase();
  if (!q || /\s/.test(q) || data.total === 0) return;
  const marks = new Set();
  for (const h of data.hits) {
    for (const m of (h.nameHtml || '').matchAll(/<mark>(.*?)<\/mark>/g)) marks.add(m[1].toLowerCase());
  }
  if (marks.size === 0 || marks.has(q)) return;
  const rule = (state.rules || []).find((r) => ruleTerms(r.synonyms).includes(q));
  const p = document.createElement('p');
  p.append('Results found with the synonyms of ');
  const s = document.createElement('strong'); s.textContent = `“${data.query}”`; p.append(s, `: ${[...marks].join(', ')}`);
  els.note.replaceChildren(p);
  if (rule) {
    const r = document.createElement('p');
    r.className = 'synonym-note__rule';
    r.textContent = `Active rule: ${rule.synonyms}`;
    els.note.append(r);
  }
  els.note.hidden = false;
}

function renderFacets(data) {
  const buttons = [];
  const all = facetButton('All', data.categories.reduce((n, c) => n + c.count, 0), '');
  buttons.push(all);
  for (const c of data.categories) buttons.push(facetButton(c.key, c.count, c.key));
  els.facets.replaceChildren(...buttons);
  els.facets.hidden = data.categories.length === 0;
}
function facetButton(label, n, value) {
  const b = document.createElement('button');
  b.type = 'button'; b.className = 'facet'; b.setAttribute('aria-pressed', String(state.category === value));
  b.append(label);
  const c = document.createElement('span'); c.className = 'facet__n'; c.textContent = n; b.append(c);
  b.addEventListener('click', () => { state.category = value; runSearch({ announce: value ? `Category ${value}` : 'All categories' }); });
  return b;
}

function renderCard(p) {
  const li = document.createElement('li'); li.className = 'card';
  const sw = SWATCH[p.color] || '#C9CED4';
  const swatch = document.createElement('div'); swatch.className = 'swatch';
  swatch.style.setProperty('--sw', sw); swatch.style.setProperty('--sw-ink', inkFor(sw));
  const sku = document.createElement('span'); sku.className = 'swatch__sku'; sku.textContent = p.sku;
  const cat = document.createElement('span'); cat.className = 'swatch__cat'; cat.textContent = p.category;
  swatch.append(sku, cat);

  const body = document.createElement('div'); body.className = 'card__body';
  const name = document.createElement('h3'); name.className = 'card__name';
  if (p.nameHtml) name.innerHTML = p.nameHtml;       // already escaped by Elasticsearch (html encoder), only <mark>
  else name.textContent = p.name;
  const brand = document.createElement('p'); brand.className = 'card__brand'; brand.textContent = `${p.brand}, ${p.color}`;
  const foot = document.createElement('div'); foot.className = 'card__foot';
  const price = document.createElement('span'); price.className = 'price'; price.textContent = `${p.price} €`;
  foot.append(price);
  body.append(name, brand, foot);
  li.append(swatch, body);
  return li;
}

// ---------- Behind the scenes ----------
const ruleTerms = (syn) => syn.split(/=>|,/).map((t) => t.trim().toLowerCase()).filter(Boolean);

async function pollBackstage() {
  let data;
  try { data = await getJSON('/api/backstage'); hideStageError(); }
  catch (e) { showStageError(`Elasticsearch unreachable: ${e.message}`); return; }

  if (data.errors && data.errors.length) showStageError(data.errors.join(' | '));
  else hideStageError();
  if (data.products != null) els.count.textContent = `${data.products} items`;

  if (data.rules) {
    const ids = new Set(data.rules.map((r) => r.id));
    const signature = JSON.stringify(data.rules);
    const changed = state.rules !== null && JSON.stringify(state.rules) !== signature;
    if (state.knownRuleIds) for (const id of ids) if (!state.knownRuleIds.has(id)) state.newRuleIds.add(id);
    state.knownRuleIds = ids;
    state.rules = data.rules;
    if (changed) onRulesChanged();
  }
  if (data.zeroTerms) state.zeroTerms = data.zeroTerms;
  renderZero(); renderRules();
}

function renderZero() {
  const covered = (term) => (state.rules || []).some((r) => ruleTerms(r.synonyms).includes(term));
  if (state.zeroTerms.length === 0) {
    els.zeroList.replaceChildren(emptyItem('No searches without results.'));
    return;
  }
  els.zeroList.replaceChildren(...state.zeroTerms.map((z) => {
    const li = document.createElement('li');
    const row = document.createElement('div'); row.className = 'row';
    const t = document.createElement('span'); t.className = 'term'; t.textContent = z.term;
    const n = document.createElement('span'); n.className = 'n'; n.textContent = `${z.count} ${z.count === 1 ? 'search' : 'searches'}`;
    row.append(t, n); li.append(row);
    if (covered(z.term)) { const s = document.createElement('span'); s.className = 'state'; s.textContent = 'Covered by a synonym rule'; li.append(s); }
    return li;
  }));
}

function renderRules() {
  const rules = state.rules || [];
  if (rules.length === 0) { els.rulesList.replaceChildren(emptyItem('No rules.')); return; }
  els.rulesList.replaceChildren(...rules.map((r) => {
    const li = document.createElement('li');
    if (state.newRuleIds.has(r.id)) li.classList.add('is-new');
    const id = document.createElement('span'); id.className = 'rule__id'; id.textContent = r.id;
    if (r.id !== 'seed') { const tag = document.createElement('span'); tag.className = 'rule__tag'; tag.textContent = 'from the workflow'; id.append(tag); }
    const syn = document.createElement('span'); syn.className = 'rule__syn'; syn.textContent = r.synonyms;
    li.append(id, syn);
    return li;
  }));
}
function emptyItem(text) { const li = document.createElement('li'); li.className = 'none'; li.textContent = text; return li; }

// The rules have changed (the workflow applied the synonyms): repeats the current search without logging it.
// Elasticsearch reloads the analyzer asynchronously, so the search is retried after a moment.
function onRulesChanged() {
  if (!state.q) return;
  els.live.textContent = 'Synonyms updated: repeating the search';
  [900, 3000].forEach((ms) => setTimeout(() => runSearch({ announce: 'Synonyms updated: search repeated' }), ms));
}

function showStageError(msg) { els.stageError.textContent = msg; els.stageError.hidden = false; }
function hideStageError() { els.stageError.hidden = true; }

// ---------- Events ----------
els.form.addEventListener('submit', (e) => {
  e.preventDefault();
  state.q = els.q.value.trim(); state.category = '';
  runSearch({ log: Boolean(state.q) });
});
document.querySelectorAll('.try').forEach((b) => b.addEventListener('click', () => {
  els.q.value = b.dataset.term; els.form.requestSubmit();
}));
// ---------- Startup ----------
(async function init() {
  try {
    const cfg = await getJSON('/api/config');
    els.setName.textContent = cfg.synonymsSet;
    if (cfg.workflowsUrl) { els.wfLink.href = cfg.workflowsUrl; els.wfLink.hidden = false; }
  } catch (e) { showStageError(e.message); }
  await pollBackstage();
  await runSearch();
  setInterval(pollBackstage, 3000);
})();
