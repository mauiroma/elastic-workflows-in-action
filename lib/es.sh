#!/usr/bin/env bash
# Elasticsearch and Kibana helpers (HTTP, connectors, workflows, agents, cleanup). Sourced by the search, o11y and security modules.
: "${ES_URL:?Set ES_URL in config.env (cp config.env.example config.env)}"
: "${KIBANA_URL:?Set KIBANA_URL in config.env}"
ES_URL="${ES_URL%/}"; KIBANA_URL="${KIBANA_URL%/}"
KB_PREFIX=""; [ -n "${KIBANA_SPACE:-}" ] && KB_PREFIX="/s/${KIBANA_SPACE}"
LLM_CONNECTOR_ID="${LLM_CONNECTOR_ID:-.anthropic-claude-5.5-sonnet-chat_completion}"   # platform EIS connector (Claude 5.5 Sonnet)
LLM_CONNECTOR_MATCH="${LLM_CONNECTOR_MATCH:-claude.?5[.-]?5.*sonnet|sonnet.*5[.-]?5}"   # used only if the ID does not exist
LLM_PLACEHOLDER=".anthropic-claude-5.5-sonnet-chat_completion"          # value written in the YAML files

[ -n "${ES_API_KEY:-}" ] || die "Set ES_API_KEY in config.env"
AUTH=(-H "Authorization: ApiKey ${ES_API_KEY}")

STATE_DIR="$ROOT/.state"; mkdir -p "$STATE_DIR"

# ---------- HTTP ----------
HTTP_STATUS=""; BODY=""
_http() { # method url [curl args...]  -> sets HTTP_STATUS and BODY
  local method=$1 url=$2; shift 2
  local tmp; tmp=$(mktemp)
  HTTP_STATUS=$(curl -sS -o "$tmp" -w '%{http_code}' -X "$method" "${AUTH[@]}" "$@" "$url") \
    || { rm -f "$tmp"; die "curl failed: $method $url"; }
  BODY=$(cat "$tmp"); rm -f "$tmp"
}
ok()   { [[ "$HTTP_STATUS" =~ ^2 ]]; }
must() { ok || die "$1 -> HTTP $HTTP_STATUS: $(printf '%s' "$BODY" | head -c 700)"; }

es() { # method path [json | @file]
  local m=$1 p=$2 d=${3-}
  if [ -n "$d" ]; then _http "$m" "$ES_URL$p" -H 'Content-Type: application/json' --data-binary "$d"
  else _http "$m" "$ES_URL$p" -H 'Content-Type: application/json'; fi
}
es_bulk() { # path file.ndjson
  _http POST "$ES_URL$1" -H 'Content-Type: application/x-ndjson' --data-binary "@$2"
}
kb() { # method path [json | @file]
  local m=$1 p=$2 d=${3-}
  local h=(-H 'Content-Type: application/json' -H 'kbn-xsrf: true' -H 'Elastic-Api-Version: 2023-10-31')
  if [ -n "$d" ]; then _http "$m" "$KIBANA_URL$KB_PREFIX$p" "${h[@]}" --data-binary "$d"
  else _http "$m" "$KIBANA_URL$KB_PREFIX$p" "${h[@]}"; fi
}
bulk_ok() { printf '%s' "$BODY" | jq -e '.errors == false' >/dev/null \
  || die "Bulk request had errors: $(printf '%s' "$BODY" | jq -c '[.items[]|select(.index.error)|.index.error][0:2]')"; }

# ---------- Local state (created IDs) ----------
state_get() { [ -f "$STATE_DIR/$1" ] && awk -v k="$2" '$1==k{print $2}' "$STATE_DIR/$1" | tail -1 || true; }
state_set() { touch "$STATE_DIR/$1"; grep -v "^$2 " "$STATE_DIR/$1" > "$STATE_DIR/$1.tmp" || true
              echo "$2 $3" >> "$STATE_DIR/$1.tmp"; mv "$STATE_DIR/$1.tmp" "$STATE_DIR/$1"; }

# ---------- Connectors ----------
upsert_connector() { # id type config_json secrets_json
  local id=$1 type=$2 config=$3 secrets=$4
  kb GET "/api/actions/connector/$id"
  if ok; then
    kb PUT "/api/actions/connector/$id" "$(jq -n --arg n "$id" --argjson c "$config" --argjson s "$secrets" '{name:$n,config:$c,secrets:$s}')"
  else
    kb POST "/api/actions/connector/$id" "$(jq -n --arg n "$id" --arg t "$type" --argjson c "$config" --argjson s "$secrets" '{name:$n,connector_type_id:$t,config:$c,secrets:$s}')"
  fi
  must "connector $id"; log "connector $id ready"
}
connector_exists() { kb GET "/api/actions/connector/$1"; ok; }

# ---------- LLM connector (Elastic Inference Service) ----------
# The preconfigured platform connector is used (EIS, Anthropic Claude 5.5 Sonnet).
# Nothing is created: the script checks that LLM_CONNECTOR_ID exists; if it is missing, it looks the connector up by id/name (LLM_CONNECTOR_MATCH).
resolve_llm() {
  kb GET "/api/actions/connector/$LLM_CONNECTOR_ID"
  if ok; then log "EIS LLM connector: $LLM_CONNECTOR_ID"; return 0; fi
  warn "LLM connector '$LLM_CONNECTOR_ID' not found in the space: looking it up by name."
  local found=""
  kb GET "/api/actions/connectors"
  if ok; then
    found=$(printf '%s' "$BODY" | jq -r --arg re "$LLM_CONNECTOR_MATCH" \
      '[.[] | select(((.id + " " + .name) | test($re; "i")))][0].id // empty')
  fi
  if [ -n "$found" ]; then LLM_CONNECTOR_ID=$found; log "EIS LLM connector: $LLM_CONNECTOR_ID"
  else warn "No LLM connector found: AI steps will fail. Set LLM_CONNECTOR_ID in config.env (ID in Stack Management > Connectors)."; fi
}

# ---------- Per-demo setup (connectors and pipelines with the demo prefix) ----------
notify_connector() { # checks the recipient and the prebuilt SMTP connector
  : "${NOTIFY_EMAIL_TO:?set NOTIFY_EMAIL_TO in config.env (recipient of the notification emails)}"
  resolve_smtp
}
# Prebuilt Elastic Cloud SMTP connector (preconfigured, not created by the scripts)
resolve_smtp() {
  kb GET "/api/actions/connector/$SMTP_CONNECTOR_ID"
  if ok; then log "SMTP connector: $SMTP_CONNECTOR_ID"; return 0; fi
  kb GET "/api/actions/connectors"
  local found=""
  ok && found=$(printf '%s' "$BODY" | jq -r --arg n "$SMTP_CONNECTOR_NAME" '[.[]|select(.name==$n)][0].id // empty')
  [ -n "$found" ] || die "SMTP connector '$SMTP_CONNECTOR_ID' / '$SMTP_CONNECTOR_NAME' not found in the space (Stack Management > Connectors). Set SMTP_CONNECTOR_ID in config.env."
  SMTP_CONNECTOR_ID=$found; log "SMTP connector: $SMTP_CONNECTOR_ID"
}
timestamp_pipeline() { # name
  log "Pipeline $1"
  es PUT "/_ingest/pipeline/$1" "{\"_meta\":{\"labels\":[\"$LABEL_SEARCH\"]},\"processors\":[{\"set\":{\"field\":\"@timestamp\",\"value\":\"{{_ingest.timestamp}}\"}}]}"
  must "pipeline $1"
}
setup_search() { timestamp_pipeline wf-search-set-timestamp; notify_connector; resolve_llm; }
setup_o11y()   { notify_connector; resolve_llm; }
setup_sec()    { notify_connector; resolve_llm; }

# ---------- Workflow ----------
render_yaml() { # replaces the placeholders in a workflow YAML: LLM connector, __SMTP_CONNECTOR__, __NOTIFY_EMAIL_TO__, __KIBANA_BASE__ (Kibana URL + /s/<space> when the space is not the default). Prints the temp file path
  local out; out=$(mktemp)
  sed -e "s/connector-id: ${LLM_PLACEHOLDER//./\\.}/connector-id: ${LLM_CONNECTOR_ID:-$LLM_PLACEHOLDER}/" \
      -e "s/__SMTP_CONNECTOR__/$SMTP_CONNECTOR_ID/g" \
      -e "s|__KIBANA_BASE__|${KIBANA_URL%/}${KB_PREFIX}|g" \
      -e "s/__NOTIFY_EMAIL_TO__/${NOTIFY_EMAIL_TO//\//\\/}/g" "$1" > "$out"
  echo "$out"
}
workflow_id() { local i; i=$(state_get workflows "$1"); echo "${i:-$1}"; }
deploy_workflow() { # name file.yaml
  local name=$1 file=$2 y id
  y=$(render_yaml "$file"); id=$(workflow_id "$name")
  kb GET "/api/workflows/workflow/$id"
  if ok; then
    kb PUT "/api/workflows/workflow/$id" "$(jq -n --rawfile y "$y" '{yaml:$y,enabled:true}')"
    must "workflow update $name"
  else
    kb POST "/api/workflows/workflow" "$(jq -n --rawfile y "$y" --arg id "$name" '{yaml:$y,id:$id}')"
    must "workflow creation $name"
    id=$(printf '%s' "$BODY" | jq -r '.id // empty' 2>/dev/null || true); id=${id:-$name}
  fi
  rm -f "$y"; state_set workflows "$name" "$id"; log "workflow $name (id: $id)"
}

# ---------- Agent Builder ----------
upsert_tool() { # id body_json(id,type,description,tags,configuration)
  local id=$1 body=$2
  kb GET "/api/agent_builder/tools/$id"
  if ok; then kb PUT "/api/agent_builder/tools/$id" "$(jq 'del(.id,.type)' <<<"$body")"
  else kb POST "/api/agent_builder/tools" "$body"; fi
  must "tool $id"; log "tool $id ready"
}
upsert_agent() { # id body_json(id,name,description,labels,configuration)
  local id=$1 body=$2
  kb GET "/api/agent_builder/agents/$id"
  if ok; then kb PUT "/api/agent_builder/agents/$id" "$(jq 'del(.id,.name)' <<<"$body")"
  else kb POST "/api/agent_builder/agents" "$body"; fi
  must "agent $id"; log "agent $id ready"
}

preflight() {
  es GET "/"; must "Elasticsearch unreachable ($ES_URL)"
  local v; v=$(printf '%s' "$BODY" | jq -r '.version.number')
  log "Elasticsearch $v"
  local maj min; maj=${v%%.*}; min=${v#*.}; min=${min%%.*}
  if [ "$maj" -lt 9 ] || { [ "$maj" -eq 9 ] && [ "$min" -lt 5 ]; }; then
    warn "The runbook requires Elastic 9.5+ (9.6 recommended): waitForApproval is not available in earlier versions."
  fi
  kb GET "/api/status"; must "Kibana unreachable ($KIBANA_URL)"
  log "Kibana reachable${KIBANA_SPACE:+ (space: $KIBANA_SPACE)}"
}


# ---------- Deletion (used by the cleanup commands) ----------
del() { kb DELETE "$2"; log " $1 -> HTTP $HTTP_STATUS"; }
del_cases() { # tag
  for owner in securitySolution observability; do
    kb GET "/api/cases/_find?tags=$1&owner=$owner&perPage=100"
    if ok; then
      ids=$(printf '%s' "$BODY" | jq -c '[(.cases // [])[].id]')
      if [ -n "$ids" ] && [ "$ids" != "[]" ]; then
        _http DELETE "$KIBANA_URL$KB_PREFIX/api/cases" -G --data-urlencode "ids=$ids" -H 'kbn-xsrf: true'
        log " $owner cases with tag $1: $ids -> HTTP $HTTP_STATUS"
      fi
    fi
  done
}
close_cases() { # tag: closes open or in-progress cases (does not delete them)
  local owner
  for owner in securitySolution observability; do
    kb GET "/api/cases/_find?tags=$1&owner=$owner&status=open&status=in-progress&perPage=100"
    if ok; then
      local n body
      n=$(printf '%s' "$BODY" | jq '(.cases // []) | length')
      if [ "$n" -gt 0 ]; then
        body=$(printf '%s' "$BODY" | jq -c '{cases: [.cases[] | {id, version, status: "closed"}]}')
        kb PATCH "/api/cases" "$body"
        if ok; then log " $owner cases with tag $1 closed: $n"
        else warn "Closing $owner cases failed (HTTP $HTTP_STATUS): $(printf '%s' "$BODY" | head -c 300)"; fi
      fi
    fi
  done
}
del_workflows() { for w in "$@"; do del "workflow $w" "/api/workflows/workflow/$(workflow_id "$w")?force=true"; done; }
