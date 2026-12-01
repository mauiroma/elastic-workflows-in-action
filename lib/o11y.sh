#!/usr/bin/env bash
# Observability demo on microservices (prefix wf-o11y, label "o11y").
#
# Usage: ./demo.sh o11y <command> [arguments]
#   setup [--no-app]       wf-o11y-ms-sre agent, workflow, rule (enabled) and starts the app (--no-app: Elastic objects only)
#   app start|stop|status|clean   OpenTelemetry Demo application (docker): clones it, connects the Collector to Elastic, starts it
#   status                 health per service (requests, errors, p95: last 5 minutes vs previous 30)
#   degrade <scenario>     java-ad | dotnet-cart | python-recommendation | off (off also closes open wf-o11y-ms cases)
#   cleanup                removes everything: wf-o11y objects and the app (containers, volumes, images)
#
# App variables (config.env): OTLP_ENDPOINT (the data is sent with ES_API_KEY), OTEL_DEMO_DIR (default ~/opentelemetry-demo), OTEL_DEMO_REF (default main).


DEMO_DIR="${OTEL_DEMO_DIR:-$HOME/opentelemetry-demo}"
DEMO_REF="${OTEL_DEMO_REF:-main}"
EXTRAS="$DEMO_DIR/src/otel-collector/otelcol-config-extras.yml"
FLAGS_FILE="$DEMO_DIR/src/flagd/demo.flagd.json"
RULE_ID="wf-o11y-ms-service-degradation"

need() { command -v "$1" >/dev/null 2>&1 || die "'$1' must be installed"; }

# ---------------------------------------------------------------- setup
o11y_setup() {
  local app=yes; for a in "$@"; do case "$a" in --no-app) app=no ;; *) die "Unknown option: $a" ;; esac; done
  preflight
  setup_o11y

  if [ "$app" = yes ]; then o11y_app start; else log "App skipped (--no-app)"; fi

  log "Checking telemetry (last 15 minutes)"
  es POST "/_query" '{"query":"FROM traces-*.otel-* | WHERE @timestamp >= NOW() - 15 minutes AND kind == \"Server\" | STATS requests = COUNT(*) BY service.name | SORT requests DESC | LIMIT 30"}'
  if ok && [ "$(printf '%s' "$BODY" | jq '.values | length')" -gt 0 ]; then
    log "Services sending traces:"; printf '%s' "$BODY" | jq -r '.values[] | "  \(.[1])\t\(.[0])"'
  else
    if [ "$app" = yes ]; then warn "No traces in the last 15 minutes. The app was just started: wait 2-3 minutes and check with ./demo.sh o11y status."
    else warn "No traces in the last 15 minutes and the app was skipped (--no-app): start it with ./demo.sh o11y app start."; fi
  fi

  log "Agent wf-o11y-ms-sre [label: $LABEL_O11Y]"
  local INSTR='You are a senior SRE for a polyglot web store made of microservices: frontend (Node.js), ad (Java), cart (.NET), recommendation (Python), plus checkout, payment, shipping, currency, product-catalog, email and quote. Telemetry is OpenTelemetry, stored in Elastic. Query traces in traces-*.otel-* with flat OTel field names: service.name, kind (use kind == "Server" for a service own traffic), span.name, duration (nanoseconds, divide by 1000000.0 for ms), event.outcome ("failure" marks errors), @timestamp. Logs are in logs-*.otel-*. Dependencies between services are in metrics-service_destination.1m.otel-*. When asked about an incident: 1) find which service is degraded by comparing the last 10 minutes with the previous 30 minutes (request count, p95 latency, error rate) for every service; 2) localize the failing operation with span.name; 3) check the impact on its callers, starting from the frontend; 4) find when the degradation started with 1 minute buckets; 5) read the error messages in logs for that service. Commit to a verdict (healthy, degraded, unhealthy) and name the service and its language. Do not speculate about causes that no signal measured. Answer in at most 10 lines.'
  upsert_agent wf-o11y-ms-sre "$(jq -n --arg i "$INSTR" --arg l "$LABEL_O11Y" '{
    id: "wf-o11y-ms-sre", name: "MS SRE",
    description: "SRE for the microservices web store: finds the degraded service, its start time and the impact on callers.",
    labels: [$l, "wf-o11y"],
    configuration: { instructions: $i,
      tools: [ { tool_ids: ["platform.core.generate_esql","platform.core.execute_esql","platform.core.get_index_mapping","platform.core.index_explorer"] } ] } }')"

  deploy_workflow wf-o11y-ms-degradation-triage "$ROOT/workflows/wf-o11y-ms-degradation-triage.yaml"

  log "Rule $RULE_ID (enabled) [tag: $LABEL_O11Y]"
  kb DELETE "/api/alerting/rule/$RULE_ID"
  local RULE
  RULE=$(jq -n --arg l "$LABEL_O11Y" --arg q 'FROM traces-*.otel-*
| WHERE kind == "Server" AND @timestamp >= NOW() - 5 minutes
    AND service.name != "load-generator" AND service.name != "frontend-proxy"
| STATS requests = COUNT(*),
        failures = COUNT(*) WHERE event.outcome == "failure"
    BY service.name
| EVAL error_rate = ROUND(COALESCE(failures, 0)::double / requests, 4)
| WHERE requests >= 20 AND error_rate > 0.05
| KEEP service.name, requests, failures, error_rate' '{
    name: "wf-o11y-ms-service-degradation", rule_type_id: ".es-query", consumer: "alerts", enabled: true,
    schedule: { interval: "1m" }, tags: [$l, "wf-o11y", "wf-o11y-ms"],
    params: { searchType: "esqlQuery", esqlQuery: { esql: $q }, timeField: "@timestamp",
      timeWindowSize: 5, timeWindowUnit: "m", size: 0, threshold: [0], thresholdComparator: ">",
      excludeHitsFromPreviousRun: false, sourceFields: [] } }')
  # Attach the workflow to the rule: "Run Workflow" system action, one run per alert.
  local WF_ID RULE_WF; WF_ID=$(workflow_id wf-o11y-ms-degradation-triage)
  RULE_WF=$(printf '%s' "$RULE" | jq --arg w "$WF_ID" '. + {actions: [ {
    id: "system-connector-.workflows",
    params: { subAction: "run", subActionParams: { workflowId: $w, summaryMode: false } } } ]}')
  WF_ATTACHED=no
  kb POST "/api/alerting/rule/$RULE_ID" "$RULE_WF"
  if ok; then WF_ATTACHED=yes; log "rule created with the 'Run Workflow' action -> wf-o11y-ms-degradation-triage"
  else
    warn "Rule with the workflow action failed (HTTP $HTTP_STATUS): $(printf '%s' "$BODY" | head -c 300). Retrying without the action."
    kb POST "/api/alerting/rule/$RULE_ID" "$RULE"
    if ok; then log "rule created (without the workflow action)"; else warn "Rule creation failed (HTTP $HTTP_STATUS): $(printf '%s' "$BODY" | head -c 400)"
      todo "Create the rule by hand: Observability > Alerts > Manage rules > Elasticsearch query (ES|QL), query in lib/o11y.sh (o11y_setup function)"; fi
  fi

  echo
  if [ "$WF_ATTACHED" = yes ]; then log "Rule $RULE_ID: enabled, with the 'Run Workflow' action set (wf-o11y-ms-degradation-triage). Nothing to do by hand."
  else todo "Rule $RULE_ID: add the 'Run Workflow' action -> wf-o11y-ms-degradation-triage (one run per alert). The rule is already enabled."; fi
  log "Next: ./demo.sh o11y status (health check) | Live degradation: ./demo.sh o11y degrade java-ad | Restore: ./demo.sh o11y degrade off"
}

# ---------------------------------------------------------------- app (OpenTelemetry Demo)
write_extras() {
  local key="${ES_API_KEY:-}"
  [ -n "${OTLP_ENDPOINT:-}" ] || die "Set OTLP_ENDPOINT in config.env (Elastic managed OTLP endpoint)"
  [ -n "$key" ] || die "Set ES_API_KEY in config.env"
  case "$OTLP_ENDPOINT" in *intake/v2/events*) die "OTLP_ENDPOINT points to APM Server: the managed OTLP endpoint is required";; esac
  [ -f "$EXTRAS" ] && [ ! -f "$EXTRAS.orig" ] && cp "$EXTRAS" "$EXTRAS.orig"
  # NEW pipelines (traces/elastic, ...): the Collector merges maps and only replaces arrays,
  # so the demo's original pipelines (spanmetrics included) stay intact.
  local old_umask; old_umask=$(umask); umask 077
  cat > "$EXTRAS" <<YAML
# Generated by ./demo.sh o11y. Contains a credential: do not commit this file.
exporters:
  otlp/elastic:
    endpoint: "${OTLP_ENDPOINT#https://}"
    headers:
      Authorization: "ApiKey ${key}"
processors:
  batch/elastic: {}
service:
  pipelines:
    traces/elastic:
      receivers: [otlp]
      processors: [batch/elastic]
      exporters: [otlp/elastic]
    metrics/elastic:
      receivers: [otlp]
      processors: [batch/elastic]
      exporters: [otlp/elastic]
    logs/elastic:
      receivers: [otlp]
      processors: [batch/elastic]
      exporters: [otlp/elastic]
YAML
  umask "$old_umask"; chmod 600 "$EXTRAS"
  log "Collector configured to send to ${OTLP_ENDPOINT} (file: $EXTRAS)"
}

o11y_app() {
  case "${1:-}" in
    start)
      need docker; need git; need make
      docker info >/dev/null 2>&1 || die "Docker is not running"
      if [ -d "$DEMO_DIR/.git" ]; then log "Demo already cloned in $DEMO_DIR"
      else
        log "Cloning opentelemetry-demo ($DEMO_REF) into $DEMO_DIR"
        git clone --depth 1 --branch "$DEMO_REF" https://github.com/open-telemetry/opentelemetry-demo.git "$DEMO_DIR"
        touch "$DEMO_DIR/.wf-cloned"   # marker: cleanup removes the folder only if this script created it
      fi
      write_extras
      log "Starting (the first time it downloads the images: it may take a few minutes)"
      ( cd "$DEMO_DIR" && make start )
      log "Web store:      http://localhost:8080/"
      log "Load generator: http://localhost:8080/loadgen/"
      log "Feature flags:  http://localhost:8080/feature"
      log "After 2-3 minutes check the data with ./demo.sh o11y status"
      ;;
    stop)   [ -d "$DEMO_DIR" ] || die "Demo not found in $DEMO_DIR"; ( cd "$DEMO_DIR" && make stop ) ;;
    status) [ -d "$DEMO_DIR" ] || die "Demo not found in $DEMO_DIR"
            ( cd "$DEMO_DIR" && docker compose ps --format 'table {{.Service}}\t{{.State}}\t{{.Status}}' ) ;;
    clean)
      [ -d "$DEMO_DIR" ] || exit 0
      if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
        ( cd "$DEMO_DIR" && docker compose down --remove-orphans --volumes --rmi all ) || true
      else warn "Docker is not available: containers not removed"; fi
      [ -f "$EXTRAS.orig" ] && mv "$EXTRAS.orig" "$EXTRAS" && log "Restored the original otelcol-config-extras.yml"
      if [ -f "$DEMO_DIR/.wf-cloned" ]; then rm -rf "$DEMO_DIR"; log "Removed $DEMO_DIR (cloned by this script)"
      else log "The $DEMO_DIR folder was not created by this script: not deleted."; fi
      ;;
    *) die "Usage: ./demo.sh o11y app start|stop|status|clean" ;;
  esac
}

# ---------------------------------------------------------------- status
o11y_status() {
  local q='FROM traces-*.otel-*
| WHERE kind == "Server" AND @timestamp >= NOW() - 35 minutes
| EVAL window = CASE(@timestamp >= NOW() - 5 minutes, "last_5m", "previous_30m")
| STATS requests = COUNT(*),
        failures = COUNT(*) WHERE event.outcome == "failure",
        p95_ms = ROUND(PERCENTILE(duration, 95) / 1000000.0, 1)
    BY service.name, window
| EVAL error_rate = ROUND(COALESCE(failures, 0)::double / requests, 4)
| KEEP service.name, window, requests, error_rate, p95_ms
| SORT service.name, window
| LIMIT 100'
  es POST "/_query" "$(jq -n --arg q "$q" '{query:$q}')"
  must "ES|QL service status"
  local n; n=$(printf '%s' "$BODY" | jq '.values | length')
  [ "$n" -gt 0 ] || { warn "No data: is the app sending to Elastic? (./demo.sh o11y app status, then check OTLP_ENDPOINT)"; exit 1; }
  fmt() { if command -v column >/dev/null 2>&1; then column -t -s $'\t'; else cat; fi; }
  { printf 'SERVICE\tWINDOW\tREQUESTS\tERROR_RATE\tP95_MS\n'
    printf '%s' "$BODY" | jq -r '.values[] | @tsv'; } | fmt
  echo
  log "The rule fires when error_rate > 0.05 with at least 20 requests in the last 5 minutes."
}

# ---------------------------------------------------------------- degrade (flag flagd)
set_flag() { # name on|off
  local name=$1 mode=$2 variant tmp
  jq -e --arg n "$name" '.flags[$n]' "$FLAGS_FILE" >/dev/null 2>&1 || return 1
  if [ "$mode" = off ]; then variant=off
  else variant=$(jq -r --arg n "$name" '.flags[$n].variants | keys_unsorted as $k
      | if ($k|index("on")) then "on" else ([$k[] | select(. != "off")] | last) end' "$FLAGS_FILE")
  fi
  jq -e --arg n "$name" --arg v "$variant" '.flags[$n].variants | has($v)' "$FLAGS_FILE" >/dev/null || { warn "Flag $name: variant '$variant' does not exist"; return 1; }
  tmp=$(mktemp)
  jq --arg n "$name" --arg v "$variant" '.flags[$n].defaultVariant = $v' "$FLAGS_FILE" > "$tmp"
  cat "$tmp" > "$FLAGS_FILE"; rm -f "$tmp"       # cat > keeps the inode: flagd detects the change even with the bind mount
  log "flag $name -> $variant"
}

o11y_degrade() {
  [ -f "$FLAGS_FILE" ] || die "Flag file not found: $FLAGS_FILE (run ./demo.sh o11y app start first)"
  local scenario="${1:-}" CANDIDATES
  case "$scenario" in
    java-ad)               CANDIDATES="adFailure,adServiceFailure adHighCpu,adServiceHighCpu" ;;   # recommended: errors on GetAds + high CPU
    dotnet-cart)           CANDIDATES="cartFailure,cartServiceFailure" ;;                         # few errors, the rule may not fire
    python-recommendation) CANDIDATES="recommendationCacheFailure,recommendationServiceCacheFailure" ;;  # slow memory leak
    off)                   CANDIDATES="adFailure,adServiceFailure adHighCpu,adServiceHighCpu cartFailure,cartServiceFailure recommendationCacheFailure,recommendationServiceCacheFailure" ;;
    *) die "Usage: ./demo.sh o11y degrade java-ad | dotnet-cart | python-recommendation | off" ;;
  esac
  local mode=on group name done_flag; [ "$scenario" = off ] && mode=off
  for group in $CANDIDATES; do
    done_flag=no
    for name in ${group//,/ }; do
      if set_flag "$name" "$mode"; then done_flag=yes; break; fi
    done
    if [ "$done_flag" = no ]; then
      warn "None of the flags [${group}] exist in this version of the demo. Flags present:"
      jq -r '.flags | keys[]' "$FLAGS_FILE" | sed 's/^/     /' >&2
    fi
  done
  if [ "$mode" = on ]; then log "Degradation active ($scenario). Wait 2-5 minutes, then check with ./demo.sh o11y status"
  else
    log "Flags restored. The alert closes by itself at the rule's next cycle."
    log "Closing the wf-o11y-ms cases that are still open"
    close_cases wf-o11y-ms
  fi  
}

# ---------------------------------------------------------------- cleanup
o11y_cleanup() {
  [ $# -eq 0 ] || die "cleanup takes no options: it removes everything"
  log "wf-o11y (microservices)"
  del "rule $RULE_ID" "/api/alerting/rule/$RULE_ID"
  del "agent wf-o11y-ms-sre" "/api/agent_builder/agents/wf-o11y-ms-sre"
  del_workflows wf-o11y-ms-degradation-triage
  del_cases wf-o11y-ms
  [ -f "$FLAGS_FILE" ] && o11y_degrade off || true
  ( o11y_app clean )
  log "Cleanup complete"
}

o11y_main() {
  local cmd="$1"; shift
  case "$cmd" in
    setup)   o11y_setup "$@" ;;
    app)     o11y_app "$@" ;;
    status)  o11y_status ;;
    degrade) o11y_degrade "$@" ;;
    cleanup) o11y_cleanup "$@" ;;
    *) die "Usage: ./demo.sh o11y [setup [--no-app]|app start|stop|status|clean|degrade <scenario>|cleanup]" ;;
  esac
}
