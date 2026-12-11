#!/usr/bin/env bash
# Search demo (prefix wf-search, label "search"): a search with no results fixes itself.
#
# Usage: ./demo.sh search <command> [options]
#   setup [--no-app]       indices, synonyms set, pipeline, workflow, app (container). Idempotent.
#                          --no-app: Elastic objects only, the app is not started
#   reset                  quick reset between rehearsals: removes the rules created by the workflow (keeps 'seed')
#                          and regenerates the search logs with current timestamps
#   status                 shows the searched terms and the synonym rules present
#   cleanup                removes everything: wf-search objects and the app container/image
#   app [up|down|clean|logs|status]  container app with the search bar (search-app/): 81-item catalog, see docs/search-app.md.md
#


IDX_LABELS="\"_meta\":{\"labels\":[\"$LABEL_SEARCH\"],\"demo\":\"wf-search\"}"

seed_logs() { # generates the simulated search logs (timestamp = now, via pipeline)
  local tmp; tmp=$(mktemp)
  add() { for _ in $(seq 1 "$3"); do
    printf '{"index":{"_index":"wf-search-logs"}}\n{"query_term":"%s","result_count":%s}\n' "$1" "$2" >> "$tmp"; done; }
  add sneakers 0 3; add sweatshirt 0 2; add sweatpants 0 1; add tee 1 1
  es_bulk "/_bulk?pipeline=wf-search-set-timestamp&refresh=wait_for" "$tmp"; must "bulk wf-search-logs"; bulk_ok
  rm -f "$tmp"
}

check_zero() {
  es POST "/wf-search-products/_search" '{"size":0,"track_total_hits":true,"query":{"match":{"name":"sneakers"}}}'
  must "verification search"
  printf '%s' "$BODY" | jq '.hits.total.value'
}

search_setup() {
  local app=yes; for a in "$@"; do case "$a" in --no-app) app=no ;; *) die "Unknown option: $a" ;; esac; done
  preflight
  setup_search

  log "Cleaning up any previous objects"
  es DELETE "/wf-search-products,wf-search-logs"; ok || [ "$HTTP_STATUS" = 404 ] || must "index deletion"

  log "Synonyms set wf-search-product-synonyms (only the 'seed' rule)"
  es PUT "/_synonyms/wf-search-product-synonyms" '{"synonyms_set":[{"id":"seed","synonyms":"tee, t-shirt"}]}'
  must "synonyms set (requires the cluster privilege manage_search_synonyms)"

  log "Index wf-search-products [label: $LABEL_SEARCH]"
  es PUT "/wf-search-products" "{
    \"settings\": { \"analysis\": {
      \"filter\": { \"wf_search_synonyms\": { \"type\": \"synonym_graph\", \"synonyms_set\": \"wf-search-product-synonyms\", \"updateable\": true } },
      \"analyzer\": { \"wf_search_analyzer\": { \"tokenizer\": \"standard\", \"filter\": [\"lowercase\", \"wf_search_synonyms\"] } } } },
    \"mappings\": { $IDX_LABELS, \"properties\": {
      \"name\": { \"type\": \"text\", \"analyzer\": \"standard\", \"search_analyzer\": \"wf_search_analyzer\" },
      \"category\": { \"type\": \"keyword\" },
      \"price\": { \"type\": \"float\" },
      \"sku\": { \"type\": \"keyword\" }, \"brand\": { \"type\": \"keyword\" }, \"color\": { \"type\": \"keyword\" } } }
  }"
  must "index wf-search-products"

  local tmp; tmp=$(mktemp)
  [ -f "$ROOT/search-app/products.json" ] || die "Missing $ROOT/search-app/products.json"
  jq -c '.[] | ({index:{_index:"wf-search-products",_id:.sku}}, .)' "$ROOT/search-app/products.json" > "$tmp"
  es_bulk "/_bulk?refresh=wait_for" "$tmp"; must "bulk wf-search-products"; bulk_ok; rm -f "$tmp"

  log "Index wf-search-logs [label: $LABEL_SEARCH]"
  es PUT "/wf-search-logs" "{\"mappings\":{ $IDX_LABELS, \"properties\":{
    \"@timestamp\":{\"type\":\"date\"},\"query_term\":{\"type\":\"keyword\"},\"result_count\":{\"type\":\"integer\"}}}}"
  must "index wf-search-logs"
  seed_logs

  deploy_workflow wf-search-zero-results-fix "$ROOT/workflows/wf-search-zero-results-fix.yaml"

  log "Check: 'sneakers' must return 0 results"
  local hits; hits=$(check_zero)
  [ "$hits" = "0" ] && log "OK: 0 results" || warn "Expected 0 results, found $hits"
  search_status

  echo
  log "Search demo ready. To run the workflow: Kibana > Workflows > wf-search-zero-results-fix > Play."
  log "Reset between rehearsals: ./demo.sh search reset"
  if [ "$app" = yes ]; then search_app up; else log "App skipped (--no-app)"; fi
}

search_reset() {
  es GET "/_synonyms/wf-search-product-synonyms?size=1000"; must "reading synonyms set"
  for id in $(printf '%s' "$BODY" | jq -r '.synonyms_set[].id | select(. != "seed")'); do
    es DELETE "/_synonyms/wf-search-product-synonyms/$id"; must "deleting rule $id"; log "removed rule $id"
  done
  es POST "/wf-search-logs/_delete_by_query?refresh=true" '{"query":{"match_all":{}}}'; must "emptying logs"
  seed_logs
  log "Reset complete: 'sneakers' -> $(check_zero) results (expected 0)"
}

search_status() {
  es POST "/_query" '{"query":"FROM wf-search-logs | STATS searched = COUNT(*) BY query_term, result_count | SORT searched DESC"}'
  must "ES|QL log"; printf '%s' "$BODY" | jq -c '.values[]'
}

search_cleanup() {
  [ $# -eq 0 ] || die "cleanup takes no options: it removes everything"
  log "wf-search"
  del_workflows wf-search-zero-results-fix
  es DELETE "/wf-search-products,wf-search-logs?ignore_unavailable=true"; log " indices -> HTTP $HTTP_STATUS"
  es DELETE "/_synonyms/wf-search-product-synonyms"; log " synonyms set -> HTTP $HTTP_STATUS"
  es DELETE "/_ingest/pipeline/wf-search-set-timestamp"; log " pipeline -> HTTP $HTTP_STATUS"
  if command -v docker >/dev/null 2>&1; then search_app clean || warn "App container not removed"; fi
  log "Cleanup complete"
}

search_app() { # container app with the search bar (search-app/ folder)
  command -v docker >/dev/null 2>&1 || die "Docker (with the 'docker compose' plugin) is required for the app"
  [ -f "$ROOT/config.env" ] || die "Missing config.env"
  local sub="${1:-up}"; [ $# -gt 0 ] && shift
  # Link shown by the app: generated from KIBANA_URL and the space (no config needed)
  export WORKFLOWS_URL="${KIBANA_URL%/}${KB_PREFIX}/app/workflows"
  local dc=(docker compose -f "$ROOT/search-app/docker-compose.yml" --env-file "$ROOT/config.env")
  case "$sub" in
    up)     "${dc[@]}" up -d --build
            log "Search app: http://localhost:${APP_PORT:-18080}  (try 'sneakers': 0 results until the workflow applies the synonyms)" ;;
    down)   "${dc[@]}" down ;;
    clean)  "${dc[@]}" down --remove-orphans --volumes --rmi local ;;
    logs)   "${dc[@]}" logs -f --tail=50 ;;
    status) "${dc[@]}" ps ;;
    *) die "Usage: ./demo.sh search app [up|down|clean|logs|status]" ;;
  esac
}

search_main() {
  local cmd="$1"; shift
  case "$cmd" in
    setup)   search_setup "$@" ;;
    reset)   search_reset ;;
    status)  search_status ;;
    cleanup) search_cleanup "$@" ;;
    app)     search_app "$@" ;;
    *) die "Usage: ./demo.sh search [setup [--no-app]|reset|status|cleanup|app [up|down|clean|logs|status]]" ;;
  esac
}
