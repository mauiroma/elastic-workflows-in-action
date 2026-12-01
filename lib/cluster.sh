#!/usr/bin/env bash
# Recreates the demo cluster on Elastic Cloud with Terraform (provider elastic/ec).
#
# Usage: ./demo.sh cluster <command>
#   up        create the deployment and an API key (default Kibana space), update config.env
#   plan      show what Terraform would do
#   status    print the endpoints
#   down      DESTROY the deployment (asks for confirmation)
#
# Requirements: terraform, curl, jq, and EC_API_KEY (Elastic Cloud API key) in config.env or exported.
# Variables: terraform/terraform.tfvars (see terraform.tfvars.example); the deployment name
# can be set with CLUSTER_NAME in config.env (takes precedence).
# Secrets (elastic password) are never printed: they are used only to create the API key.
TF_DIR="$ROOT/terraform"; CFG="$ROOT/config.env"
NAME_ARGS=()

tf() { local c="$1"; shift; case "$c" in apply|plan|destroy) terraform -chdir="$TF_DIR" "$c" ${NAME_ARGS[@]+"${NAME_ARGS[@]}"} "$@" ;; *) terraform -chdir="$TF_DIR" "$c" "$@" ;; esac; }
tfout() { tf output -raw "$1"; }

# set_cfg KEY VALUE: replaces (or appends) KEY="VALUE" in config.env, keeping the rest untouched
set_cfg() {
  local k="$1" v="$2" tmp; tmp="$(mktemp)"
  [ -f "$CFG" ] || { cp "$ROOT/config.env.example" "$CFG"; chmod 600 "$CFG"; }
  if grep -qE "^#?${k}=" "$CFG"; then
    awk -v k="$k" -v v="$v" '$0 ~ "^#?"k"=" && !done { print k"=\""v"\""; done=1; next } { print }' "$CFG" > "$tmp"
  else printf '%s="%s"\n' "$k" "$v" >> "$tmp"; cat "$CFG" >> "$tmp"; fi
  cat "$tmp" > "$CFG"; rm -f "$tmp"
}

cluster_up() {
  [ -f "$TF_DIR/terraform.tfvars" ] || { cp "$TF_DIR/terraform.tfvars.example" "$TF_DIR/terraform.tfvars"; warn "Created terraform/terraform.tfvars from the example (defaults used): check region/template."; }
  tf init -input=false
  tf apply -input=false -auto-approve
  local es kb pw user
  es="$(tfout es_url)"; kb="$(tfout kibana_url)"; user="$(tfout elastic_username)"; pw="$(tfout elastic_password)"

  log "Waiting for Elasticsearch and Kibana"
  local i
  for i in $(seq 1 60); do
    curl -fsS -u "$user:$pw" "$es/" >/dev/null 2>&1 && curl -fsS -u "$user:$pw" "$kb/api/status" >/dev/null 2>&1 && break
    [ "$i" = 60 ] && die "Cluster not reachable after 10 minutes"; sleep 10
  done

  local code
  log "Enabling the Workflows UI (best effort)"
  code=$(curl -s -o /dev/null -w '%{http_code}' -u "$user:$pw" -H 'kbn-xsrf: true' -H 'Content-Type: application/json' \
    -X POST "$kb/api/kibana/settings" -d '{"changes":{"workflows:ui:enabled":true}}')
  [ "$code" = 200 ] || warn "Could not set workflows:ui:enabled (HTTP $code): enable 'Elastic Workflows' in Stack Management > Advanced Settings."

  log "Creating an API key for the scripts"
  local key
  key=$(curl -fsS -u "$user:$pw" -H 'Content-Type: application/json' -X POST "$es/_security/api_key" \
    -d "$(jq -nc --arg n "workflow-demo-$(date +%Y%m%d%H%M)" '{name:$n}')" | jq -r '.encoded') || die "API key creation failed"
  [ -n "$key" ] && [ "$key" != null ] || die "API key creation failed"

  log "Direct endpoints (Elastic Cloud API, best effort)"
  local did dep otlp
  did="$(tfout deployment_id)"
  dep=$(curl -fsS -H "Authorization: ApiKey $EC_API_KEY" "https://api.elastic-cloud.com/api/v1/deployments/$did" 2>/dev/null || true)
  otlp=$(printf '%s' "$dep" | jq -r '[.. | strings | select(test("^https://[^/]+\\.ingest\\."))] | first // empty' 2>/dev/null || true)
  if [ -n "$otlp" ]; then
    otlp="${otlp%/}"; otlp="${otlp%:443}"
    set_cfg OTLP_ENDPOINT "$otlp:443"
    log "OTLP_ENDPOINT written to config.env"
  else
    warn "OTLP endpoint not found in the Cloud API response: copy it from Cloud console > deployment > Managed OTLP into OTLP_ENDPOINT."
  fi
  # Direct endpoints in the same style as OTLP: <alias>.es|kb.<region>.<cloud>.cloud.es.io (as in the Cloud console)
  # (the provider's https_endpoint uses the deployment ID, so they are built from alias + region)
  local alias rc
  alias="$(tfout alias 2>/dev/null || true)"
  rc="${es#https://}"; rc="${rc%%:*}"; rc="${rc#*.}"; rc="${rc%.cloud.es.io}"   # e.g. europe-west1.gcp
  if [ -n "$alias" ] && [ "$alias" != null ] && [ -n "$rc" ] && case "$es" in *.cloud.es.io*) true ;; *) false ;; esac; then
    es="https://$alias.es.$rc.cloud.es.io"; kb="https://$alias.kb.$rc.cloud.es.io"
    log "Direct endpoints: $es"
  else
    warn "Alias/region not available: ES_URL and KIBANA_URL use the terraform endpoints (deployment ID)."
  fi
  set_cfg ES_URL "$es"; set_cfg KIBANA_URL "$kb"; set_cfg KIBANA_SPACE ""; set_cfg ES_API_KEY "$key"
  # Placeholder for the one value the script cannot know (the demo setup requires it)
  grep -qE '^#?NOTIFY_EMAIL_TO=' "$CFG" || printf '\n# Notifications: recipient of the emails (required)\nNOTIFY_EMAIL_TO=""\n' >> "$CFG"
  chmod 600 "$CFG"
  log "config.env updated (ES_URL, KIBANA_URL, ES_API_KEY; KIBANA_SPACE empty = default space)."
  warn "Still manual: NOTIFY_EMAIL_TO (and OTLP_ENDPOINT if it was not found above)."
  warn "The key inherits the privileges of '$user'. Next: ./demo.sh all setup"
}

cluster_down() {
  warn "This DESTROYS the deployment and all its data."
  read -r -p "Type 'destroy' to confirm: " a; [ "$a" = destroy ] || die "Aborted"
  tf destroy -input=false -auto-approve
}

cluster_main() {
  local cmd="$1"; shift
  for b in terraform curl jq; do command -v "$b" >/dev/null 2>&1 || die "'$b' must be installed"; done
  : "${EC_API_KEY:?Set EC_API_KEY in config.env (Elastic Cloud console > Organization > API keys)}"
  # CLUSTER_NAME in config.env (if set) overrides deployment_name from terraform.tfvars
  [ -n "${CLUSTER_NAME:-}" ] && NAME_ARGS=(-var "deployment_name=$CLUSTER_NAME")
  case "$cmd" in
    up)     cluster_up ;;
    plan)   tf init -input=false >/dev/null; tf plan -input=false ;;
    status) printf 'ES_URL=%s\nKIBANA_URL=%s\n' "$(tfout es_url)" "$(tfout kibana_url)" ;;
    down)   cluster_down ;;
    *)      die "Usage: ./demo.sh cluster [up|plan|status|down]" ;;
  esac
}
