# Search demo app (Northline)

A sample clothing store with a search bar on the `wf-search-products` catalog (81 items, 11 categories).
It shows the story of the demo from the customer's side: a search finds nothing, the workflow
`wf-search-zero-results-fix` creates the synonyms, and the same search now finds the items.

## Getting started

```bash
./demo.sh search setup      # indices (81 items), synonyms set, workflow, and the app: http://localhost:18080
```

`setup` also builds and starts the container, and `./demo.sh search cleanup` removes it. `./demo.sh search app up` is kept for convenience (for example to restart only the app) but is optional.

Other commands: `./demo.sh search app down | clean | logs | status`. Requires Docker with the `docker compose` plugin.
The app reads `ES_URL` and `ES_API_KEY` from `config.env`: the key stays in the container, and the browser only talks to the app.

## How to use it in the demo

1. Search for **sneakers** (or one of the three suggestions under the bar): 0 results.
   The app logs the search in `wf-search-logs`; in the "Behind the scenes" panel the term appears among the searches without results.
2. In Kibana open **Workflows > wf-search-zero-results-fix** and press Play. The workflow reads the logs, the LLM proposes the rules, you approve.
3. As soon as the rules are applied they appear in the panel with the "from the workflow" label and the app **repeats the current search by itself**:
   now **sneakers** returns the *trainers*, highlighted, with a note showing the rule that was used.
4. To start over: `./demo.sh search reset`.

The catalog uses the same vocabulary as the demo (trainers, hoodie, joggers, t-shirt) and no name contains
*sneakers*, *sweatshirt* or *sweatpants*, the terms the workflow has to resolve.

## What the app does

| Endpoint | Purpose |
|---|---|
| `GET /api/search?q=&category=&log=1` | searches the `name` field (analyzer with synonyms), highlights the terms, and with `log=1` writes to `wf-search-logs` (pipeline `wf-search-set-timestamp`) |
| `GET /api/backstage` | synonyms set rules, searches without results in the last 24 hours, number of items |
| `GET /api/health`, `/healthz` | status of Elasticsearch / of the container |

Only submitted searches (Enter or the Search button) without a category filter are logged, not individual typed characters.

## Variables (optional)

| Variable | Default | Notes |
|---|---|---|
| `APP_PORT` | `18080` | port on your computer |
| `WORKFLOWS_URL` | empty | link of the "Open workflows in Kibana" button; `./demo.sh` generates it from `KIBANA_URL` and the space |

They are already present in `config.env.example`; `./demo.sh search app up` passes them to the container. The object names (`wf-search-products`, `wf-search-logs`, `wf-search-product-synonyms`, `wf-search-set-timestamp`) are the ones created by `search.sh`, and the app uses them as they are.

## User / API key privileges

The same as `./demo.sh search setup`: read on `wf-search-products`, write and delete on `wf-search-logs`,
the `manage_search_synonyms` cluster privilege (needed to read and, on reset, modify the synonyms).

## Test status

The backend and the frontend were tried against a simulated Elasticsearch (full scenario: search without results,
rule applied, search repeated, reset). The container build and a real Elastic cluster were not tested.
