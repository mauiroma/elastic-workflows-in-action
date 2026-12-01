#!/usr/bin/env bash
# Security demo (prefix wf-sec, label "security"): from Attack Discovery to a confirmed attack.
#
# Usage: ./demo.sh security <command> [options]
#   setup                  creates the threat intel index, the wf-sec-attack-confirm workflow, 3 supporting workflows (case, isolation request, approval), 3 Agent Builder tools (case, isolation plus an ES|QL threat-intel lookup) and the wf-sec-hunter agent
#   data [--noise]         loads the attack alerts and events, then runs Attack Discovery
#                          (--noise: adds background alerts; --no-discovery: does not run Attack Discovery)
#   data --cleanup         removes the loaded alerts and events
#   discover               runs Attack Discovery again on the last 24 hours of alerts
#   cleanup                removes everything the demo created: objects, alerts and events
#


# ---------------------------------------------------------------- setup
security_setup() {
  preflight
  setup_sec

  # Local threat intelligence: replaces an external service (e.g. VirusTotal).
  # Indicators chosen to match the skill's ransomwareChain scenario: C2 203.0.113.42 and beacon.exe.
  log "Index wf-sec-threat-intel (demo feed) [label: $LABEL_SEC]"
  es DELETE "/wf-sec-threat-intel"; ok || [ "$HTTP_STATUS" = 404 ] || must "index deletion"
  es PUT "/wf-sec-threat-intel" "{\"mappings\":{\"_meta\":{\"labels\":[\"$LABEL_SEC\"],\"demo\":\"wf-sec\"},\"properties\":{
    \"indicator\":{\"type\":\"keyword\"},\"type\":{\"type\":\"keyword\"},\"verdict\":{\"type\":\"keyword\"},
    \"threat_family\":{\"type\":\"keyword\"},\"source\":{\"type\":\"keyword\"},\"first_seen\":{\"type\":\"date\"},\"description\":{\"type\":\"text\"}}}}"
  must "index wf-sec-threat-intel"
  local tmp; tmp=$(mktemp)
  cat > "$tmp" <<'NDJSON'
{"index":{"_index":"wf-sec-threat-intel"}}
{"indicator":"203.0.113.42","type":"ip","verdict":"malicious","threat_family":"demo-c2","source":"wf-sec demo feed","first_seen":"2026-10-01T00:00:00Z","description":"Command and control server contacted by the beacon.exe implant"}
{"index":{"_index":"wf-sec-threat-intel"}}
{"indicator":"beacon.exe","type":"file_name","verdict":"malicious","threat_family":"demo-c2","source":"wf-sec demo feed","first_seen":"2026-10-01T00:00:00Z","description":"Implant dropped in C:\\ProgramData and used for C2 beaconing and file encryption"}
{"index":{"_index":"wf-sec-threat-intel"}}
{"indicator":"198.51.100.5","type":"ip","verdict":"suspicious","threat_family":"scanner","source":"wf-sec demo feed","first_seen":"2026-09-15T00:00:00Z","description":"Address seen in internet-wide scanning"}
{"index":{"_index":"wf-sec-threat-intel"}}
{"indicator":"192.0.2.10","type":"ip","verdict":"benign","threat_family":"","source":"wf-sec demo feed","first_seen":"2026-01-01T00:00:00Z","description":"Corporate gateway"}
NDJSON
  es_bulk "/_bulk?refresh=wait_for" "$tmp"; must "bulk wf-sec-threat-intel"; bulk_ok; rm -f "$tmp"

  # Workflows used by the agent as tools
  for w in wf-sec-aitool-open-case wf-sec-aitool-isolate-approval wf-sec-aitool-isolate-host; do
    deploy_workflow "$w" "$ROOT/workflows/$w.yaml"
  done

  log "Agent Builder tools (workflow type) [tag: $LABEL_SEC]"
  mk_tool() { # id workflow description
    upsert_tool "$1" "$(jq -n --arg id "$1" --arg d "$3" --arg w "$(workflow_id "$2")" --arg l "$LABEL_SEC" \
      '{id:$id,type:"workflow",description:$d,tags:[$l,"wf-sec"],configuration:{workflow_id:$w}}')"
  }
  # Enrichment is a plain query: a native ES|QL tool, no workflow needed
  upsert_tool wf-sec-esql-enrich-indicator "$(jq -n --arg l "$LABEL_SEC" '{id:"wf-sec-esql-enrich-indicator",type:"esql",
    description:"Look up an indicator (an external IP address or a suspicious file name) in the local threat intelligence index and return its verdict, threat family and source. Use it for every external IP and suspicious file name found in the attack.",
    tags:[$l,"wf-sec"],
    configuration:{query:"FROM wf-sec-threat-intel | WHERE indicator == ?indicator | KEEP indicator, type, verdict, threat_family, source, first_seen, description | LIMIT 5",
      params:{indicator:{type:"string",description:"The IP address or file name to look up"}}}}')"
  mk_tool wf-sec-aitool-open-case wf-sec-aitool-open-case "Open a high-severity security case for a confirmed attack. Inputs: a short title and a description with the evidence. Returns case_id and case_url: quote the case_url in the SOC notification and in the final summary."
  mk_tool wf-sec-aitool-isolate-host wf-sec-aitool-isolate-host "Request host isolation. It returns at once with status pending_approval: a human approves or declines by email in the background and the outcome is notified by email, so do not wait for it. Use only when the attack is confirmed and the host is still active."

  log "Agent wf-sec-hunter [label: $LABEL_SEC]"
  local INSTR="You are a SOC threat hunter. Given an Attack Discovery, look up every external IP address and suspicious file name with the enrichment tool, search related activity on the affected hosts with ES|QL, and decide whether the attack is confirmed. If confirmed, open a case and, if the host is still active, request isolation (the tool returns pending_approval at once: a human decides by email, do not wait). Finish with a 5-line executive summary for the CISO that quotes the case_url returned by the case tool and says that the isolation is pending human approval."
  upsert_agent wf-sec-hunter "$(jq -n --arg i "$INSTR" --arg l "$LABEL_SEC" '{
    id: "wf-sec-hunter", name: "Hunter",
    description: "SOC threat hunter: investigates an Attack Discovery, opens the case, requests isolation.",
    labels: [$l, "wf-sec"],
    configuration: { instructions: $i,
      tools: [ { tool_ids: ["wf-sec-esql-enrich-indicator","wf-sec-aitool-open-case","wf-sec-aitool-isolate-host",
        "platform.core.generate_esql","platform.core.execute_esql","platform.core.get_index_mapping"] } ] } }')"

  deploy_workflow wf-sec-attack-confirm "$ROOT/workflows/wf-sec-attack-confirm.yaml"

  echo
  log "Next: ./demo.sh security data (loads the attack and runs Attack Discovery)"
  todo "Then, on the attack in Security > Attack Discovery, run the action 'Run workflow' -> wf-sec-attack-confirm."
}

# ---------------------------------------------------------------- data (attack events and alerts)
# Ransomware chain on host app-staging-03 (user dave, C2 203.0.113.42, beacon.exe): 14 endpoint events and 6 synthetic alerts
# written straight into the space's alerts index. Everything carries the marker below, so `data --cleanup` removes it.
SAMPLE_MARKER="wf-sec-sample-data"
SAMPLE_INDICES="logs-system.auth-default,logs-endpoint.events.process-default,logs-endpoint.events.network-default,logs-endpoint.events.file-default"

# jq program: prints the NDJSON bulk body. Args: $space $ecs $ver $marker $noise
_sample_jq() { cat <<'JQ'
def ts(i): (now - 3600 + i * 18) | todate;
def ent: {explorer:"d0a1b2c3-0001-4aaa-bbbb-000000000001",winword:"d0a1b2c3-0002-4aaa-bbbb-000000000002",
  powershell:"d0a1b2c3-0003-4aaa-bbbb-000000000003",rundll32:"d0a1b2c3-0004-4aaa-bbbb-000000000004",
  beacon:"d0a1b2c3-0005-4aaa-bbbb-000000000005",vssadmin:"d0a1b2c3-0006-4aaa-bbbb-000000000006",
  bcdedit:"d0a1b2c3-0007-4aaa-bbbb-000000000007"};
def host: {name:"app-staging-03", id:"a1b2c3d4-host-staging-03", os:{type:"windows", family:"windows"}};
def agent: {id:"e5f6a7b8-agent-staging-03", type:"endpoint"};
def winpath: "C:\\Windows\\System32\\";
# --- events (ECS, nested) ---
def ep($ds; $cat; $type; $action): {"ecs":{"version":$ecs}, event:{kind:"event", module:"endpoint", dataset:"endpoint.events.\($ds)",
  category:[$cat], type:$type, action:$action}, host:host, agent:agent, user:{name:"dave"}, tags:[$marker],
  data_stream:{type:"logs", dataset:"endpoint.events.\($ds)", namespace:"default"}};
def proc($i; $name; $exe; $eid; $pid; $args; $cmd; $pname; $peid; $ppid): ep("process";"process";["start"];"exec")
  + {"@timestamp":ts($i), process:({name:$name, executable:$exe, entity_id:$eid, pid:$pid, args:$args, command_line:$cmd,
     parent:{name:$pname, entity_id:$peid, pid:$ppid}} | with_entries(select(.value != null)))};
def fileev($i; $type; $action; $fname; $fpath; $pname; $eid; $pid): ep("file";"file";[$type];$action)
  + {"@timestamp":ts($i), file:{name:$fname, path:$fpath, extension:($fname|split(".")|last)}, process:{name:$pname, entity_id:$eid, pid:$pid}};
def events: [
  proc(0;"WINWORD.EXE";"C:\\Program Files\\Microsoft Office\\root\\Office16\\WINWORD.EXE";ent.winword;4120;["C:\\Users\\dave\\Downloads\\Invoice_Q4_2025.docm"];"WINWORD.EXE C:\\Users\\dave\\Downloads\\Invoice_Q4_2025.docm";"explorer.exe";ent.explorer;1024),
  proc(1;"powershell.exe";winpath+"WindowsPowerShell\\v1.0\\powershell.exe";ent.powershell;7832;["-WindowStyle","Hidden","-EncodedCommand","SQBFAFgAKAAoAE4AZQB3AC0ATwBiAGoAZQBjAHQAIABOAGUAdAAuAFcAZQBiAEMAbABpAGUAbgB0ACkA"];"powershell.exe -WindowStyle Hidden -EncodedCommand SQBFAFgA...";"WINWORD.EXE";ent.winword;4120),
  (ep("network";"network";["connection","start"];"connection_attempted") + {"@timestamp":ts(2), process:{name:"powershell.exe",entity_id:ent.powershell,pid:7832},
    source:{ip:"10.0.0.50"}, destination:{ip:"203.0.113.42",port:443}, network:{transport:"tcp",direction:"egress"}}),
  proc(3;"rundll32.exe";winpath+"rundll32.exe";ent.rundll32;9104;["C:\\Windows\\System32\\comsvcs.dll,MiniDump","656","C:\\ProgramData\\lsass.dmp","full"];"rundll32.exe C:\\Windows\\System32\\comsvcs.dll,MiniDump 656 C:\\ProgramData\\lsass.dmp full";"powershell.exe";ent.powershell;7832),
  fileev(4;"creation";"creation";"beacon.exe";"C:\\ProgramData\\beacon.exe";"powershell.exe";ent.powershell;7832),
  proc(5;"beacon.exe";"C:\\ProgramData\\beacon.exe";ent.beacon;11240;null;null;"powershell.exe";ent.powershell;7832),
  proc(6;"vssadmin.exe";winpath+"vssadmin.exe";ent.vssadmin;12004;["delete","shadows","/all","/quiet"];"vssadmin.exe delete shadows /all /quiet";"beacon.exe";ent.beacon;11240),
  proc(7;"bcdedit.exe";winpath+"bcdedit.exe";ent.bcdedit;12200;["/set","{default}","recoveryenabled","no"];"bcdedit.exe /set {default} recoveryenabled no";"beacon.exe";ent.beacon;11240)
] + [ ["document1.docx.encrypted","budget.xlsx.encrypted","presentation.pptx.encrypted","database.mdb.encrypted","report.pdf.encrypted"]
      | to_entries[] | . as $e | fileev(8 + $e.key;"change";"modification";$e.value;"C:\\Users\\dave\\Documents\\\($e.value)";"beacon.exe";ent.beacon;11240) ]
  + [ fileev(13;"creation";"creation";"README_RESTORE_FILES.txt";"C:\\Users\\dave\\Desktop\\README_RESTORE_FILES.txt";"beacon.exe";ent.beacon;11240) ];
# --- alerts ---
def uuid($i; $k): "\((now|floor|tostring)[2:10])-0000-4000-a000-0000000000\($i)\($k)";
def alert($i; $rule; $rid; $sev; $risk; $desc; $tactic; $tech; $src; $msg):
  ts($i) as $t | {"@timestamp":$t, ecs:{version:$ecs},
    event:({kind:"signal"} + $src.event), message:$msg,
    kibana:{alert:{rule:{name:$rule, rule_id:$rid, uuid:uuid($i;0), rule_type_id:"siem.queryRule", type:"query", category:"Custom Query Rule",
        description:$desc, producer:"siem", consumer:"siem", tags:["Sample Data","Attack Simulation"], revision:1, parameters:{}, execution:{uuid:uuid($i;1)}},
      status:"active", workflow_status:"open", workflow_tags:[], severity:$sev, risk_score:$risk, depth:1,
      reason:"\($src.process.name // $rule) event by dave on app-staging-03", original_time:$t, uuid:uuid($i;2), url:"", start:$t, time_range:{gte:$t},
      ancestors:[{id:uuid($i;3), type:"event", index:"logs-endpoint.events-default", depth:0}]},
      space_ids:[$space], version:$ver},
    threat:[{framework:"MITRE ATT&CK", tactic:($tactic + {reference:"https://attack.mitre.org/tactics/\($tactic.id)/"}),
      technique:[$tech + {reference:"https://attack.mitre.org/techniques/\($tech.id|sub("\\.";"/"))/"}]}],
    host:host, agent:agent, user:{name:"dave"}} + ($src | del(.event));
def alerts: [
  alert(0;"Suspicious Macro Execution from Office Application";"sample-macro-execution";"high";73;
    "A Microsoft Office application spawned a suspicious child process, indicating possible macro-based malware delivery.";
    {id:"TA0001",name:"Initial Access"};{id:"T1566",name:"Phishing"};
    {event:{category:["process"],type:["start"],action:"exec",module:"endpoint"}, process:{name:"powershell.exe",entity_id:ent.powershell,pid:7832,
      command_line:"powershell.exe -WindowStyle Hidden -EncodedCommand SQBFAFgA...", parent:{name:"WINWORD.EXE",entity_id:ent.winword,pid:4120}}};
    "PowerShell spawned by Word with encoded command - likely macro payload"),
  alert(1;"C2 Beacon - Outbound Connection to Known Bad IP";"sample-c2-beacon";"critical";99;
    "A process established a network connection to a known command-and-control server.";
    {id:"TA0011",name:"Command and Control"};{id:"T1071",name:"Application Layer Protocol"};
    {event:{category:["network"],action:"connection_attempted",module:"endpoint"}, process:{name:"powershell.exe",entity_id:ent.powershell,pid:7832},
      destination:{ip:"203.0.113.42",port:443}};
    "Outbound C2 connection from PowerShell to 203.0.113.42:443"),
  alert(2;"Credential Dumping via LSASS Memory";"sample-lsass-dump-ransomware";"critical";99;
    "LSASS memory was dumped using rundll32.exe and comsvcs.dll, a common technique to extract credentials for lateral movement during a ransomware attack.";
    {id:"TA0006",name:"Credential Access"};{id:"T1003",name:"OS Credential Dumping"};
    {event:{category:["process"],type:["start"],action:"exec",module:"endpoint"}, process:{name:"rundll32.exe",entity_id:ent.rundll32,pid:9104,
      executable:winpath+"rundll32.exe", command_line:"rundll32.exe C:\\Windows\\System32\\comsvcs.dll,MiniDump 656 C:\\ProgramData\\lsass.dmp full",
      parent:{name:"powershell.exe",entity_id:ent.powershell,pid:7832}}};
    "LSASS memory dumped via rundll32/comsvcs.dll for credential theft"),
  alert(3;"Volume Shadow Copy Deletion";"sample-shadow-copy-deletion";"critical";99;
    "Volume shadow copies were deleted, a common precursor to ransomware encryption to prevent recovery.";
    {id:"TA0040",name:"Impact"};{id:"T1490",name:"Inhibit System Recovery"};
    {event:{category:["process"],type:["start"],action:"exec",module:"endpoint"}, process:{name:"vssadmin.exe",entity_id:ent.vssadmin,pid:12004,
      executable:winpath+"vssadmin.exe", command_line:"vssadmin.exe delete shadows /all /quiet", parent:{name:"beacon.exe",entity_id:ent.beacon,pid:11240}}};
    "Shadow copies deleted via vssadmin - ransomware preparation"),
  alert(4;"Ransomware - Mass File Encryption Detected";"sample-file-encryption";"critical";99;
    "A process modified multiple files adding an encryption extension, characteristic of ransomware activity.";
    {id:"TA0040",name:"Impact"};{id:"T1486",name:"Data Encrypted for Impact"};
    {event:{category:["file"],type:["change"],action:"modification",module:"endpoint"}, process:{name:"beacon.exe",entity_id:ent.beacon,pid:11240},
      file:{name:"document1.docx.encrypted",path:"C:\\Users\\dave\\Documents\\document1.docx.encrypted"}};
    "Mass file encryption detected - 5+ files renamed with .encrypted extension by beacon.exe"),
  alert(5;"Ransomware Note Created";"sample-ransom-note";"critical";99;
    "A ransom note file was created on the desktop, confirming ransomware execution.";
    {id:"TA0040",name:"Impact"};{id:"T1486",name:"Data Encrypted for Impact"};
    {event:{category:["file"],type:["creation"],action:"creation",module:"endpoint"}, process:{name:"beacon.exe",entity_id:ent.beacon,pid:11240},
      file:{name:"README_RESTORE_FILES.txt",path:"C:\\Users\\dave\\Desktop\\README_RESTORE_FILES.txt"}};
    "Ransom note README_RESTORE_FILES.txt dropped on desktop")
];
# --- background noise: successful logins on made-up hosts ---
def noise: [range(100) as $n | {"@timestamp":((now - 7200 + $n * 60) | todate), ecs:{version:$ecs}, tags:[$marker],
  event:{kind:"event",category:["authentication"],type:["start"],outcome:"success",module:"system",dataset:"system.auth",action:"logged-in"},
  user:{name:(["alice","bob","carol","erin"][$n % 4])}, host:{name:(["web-01","web-02","db-01"][$n % 3]), os:{family:"linux"}},
  source:{ip:"192.0.2.\(10 + $n % 40)"}, data_stream:{type:"logs",dataset:"system.auth",namespace:"default"}}];
(if $noise == "yes" then noise[] | {create:{_index:"logs-system.auth-default"}}, . else empty end),
(events[] | {create:{_index:"logs-endpoint.events.\(.event.dataset | sub("endpoint.events.";""))-default"}}, .),
(alerts[] | {create:{_index:$aidx}}, .)
JQ
}

security_data() {
  local MODE=generate NOISE=no DISCOVER=yes
  for a in "$@"; do case "$a" in --cleanup) MODE=cleanup ;; --noise) NOISE=yes ;; --no-discovery) DISCOVER=no ;; *) die "Usage: ./demo.sh security data [--noise] [--no-discovery] | --cleanup" ;; esac; done
  local SPACE="${KIBANA_SPACE:-default}"
  local ALERTS_INDEX=".alerts-security.alerts-${SPACE}"

  if [ "$MODE" = cleanup ]; then
    log "Removing the attack events and alerts"
    es POST "/${SAMPLE_INDICES}/_delete_by_query?ignore_unavailable=true&conflicts=proceed&refresh=true" \
      "{\"query\":{\"term\":{\"tags\":\"$SAMPLE_MARKER\"}}}"
    ok && log " events deleted: $(printf '%s' "$BODY" | jq '.deleted // 0')" || warn "events cleanup -> HTTP $HTTP_STATUS"
    es POST "/${ALERTS_INDEX}/_delete_by_query?ignore_unavailable=true&conflicts=proceed&refresh=true" \
      '{"query":{"term":{"kibana.alert.rule.tags":"Sample Data"}}}'
    ok && log " alerts deleted: $(printf '%s' "$BODY" | jq '.deleted // 0')" || warn "alerts cleanup -> HTTP $HTTP_STATUS"
    return 0
  fi

  es GET "/_alias/${ALERTS_INDEX}"
  if ! ok; then
    # The alerts index of a space is created only when a rule runs there: run a temporary rule that never matches
    log "Creating the alerts index for space $SPACE (temporary rule)"
    kb POST "/api/detection_engine/index"
    kb DELETE "/api/detection_engine/rules?rule_id=wf-sec-init-alerts-index"
    kb POST "/api/detection_engine/rules" '{"rule_id":"wf-sec-init-alerts-index","name":"wf-sec init alerts index (temporary)","description":"Creates the alerts index of this space; deleted right after","type":"query","query":"event.dataset:wf-sec-never-matches","language":"kuery","index":["wf-sec-threat-intel"],"risk_score":1,"severity":"low","interval":"1m","from":"now-2m","enabled":true,"tags":["wf-sec"]}'
    local i; for i in 1 2 3 4 5 6 7 8 9 10 11 12; do es GET "/_alias/${ALERTS_INDEX}"; ok && break; sleep 5; done
    kb DELETE "/api/detection_engine/rules?rule_id=wf-sec-init-alerts-index"
    es GET "/_alias/${ALERTS_INDEX}"
    ok || die "Index $ALERTS_INDEX not found. Open Security > Alerts in the '$SPACE' space (or create and enable a rule) and run again."
  fi

  es GET "/"; must "Elasticsearch unreachable"
  local ver ecs; ver=$(printf '%s' "$BODY" | jq -r '.version.number'); ecs="$(printf '%s' "$ver" | cut -d. -f1,2).0"

  log "Ransomware chain (14 events) and 6 synthetic alerts"; [ "$NOISE" = yes ] && log "plus 100 background login events"
  local tmp; tmp=$(mktemp)
  jq -nc --arg space "$SPACE" --arg ecs "$ecs" --arg ver "$ver" --arg marker "$SAMPLE_MARKER" --arg noise "$NOISE" --arg aidx "$ALERTS_INDEX" \
    "$(_sample_jq)" > "$tmp" || { rm -f "$tmp"; die "Could not build the sample data"; }
  es_bulk "/_bulk?refresh=wait_for" "$tmp"; rm -f "$tmp"; must "bulk sample data"; bulk_ok
  log "Indexed $(printf '%s' "$BODY" | jq '.items|length') documents"

  es POST "/${ALERTS_INDEX}/_count" '{"query":{"term":{"host.name":"app-staging-03"}}}'
  ok && log "Alerts on host app-staging-03 (the attack group): $(printf '%s' "$BODY" | jq '.count')"
  echo
  log "Security > Alerts: $KIBANA_URL$KB_PREFIX/app/security/alerts"
  if [ "$DISCOVER" = yes ] && security_discover; then
    todo "Next: on the attack in Security > Attack Discovery, run the action 'Run workflow' -> wf-sec-attack-confirm. Cleanup: ./demo.sh security cleanup"
  else
    todo "Next: Security > Attack Discovery > run Attack Discovery (check that it groups the app-staging-03 alerts, user dave), then on the attack run the action 'Run workflow' -> wf-sec-attack-confirm. Cleanup: ./demo.sh security cleanup"
  fi
}

# ---------------------------------------------------------------- Attack Discovery (runs the generation through the Kibana API)
# Non-fatal: if anything fails, the script says so and the manual step in the UI still works.
security_discover() {
  local SPACE="${KIBANA_SPACE:-default}" AIDX=".alerts-security.alerts-${KIBANA_SPACE:-default}"
  log "Attack Discovery: connector $LLM_CONNECTOR_ID, alerts in $AIDX (last 24 hours)"
  kb GET "/api/actions/connector/$LLM_CONNECTOR_ID"
  ok || { warn "LLM connector '$LLM_CONNECTOR_ID' not found (HTTP $HTTP_STATUS): run Attack Discovery from the UI."; return 1; }
  local atype; atype=$(printf '%s' "$BODY" | jq -r '.connector_type_id // .actionTypeId // empty')
  kb GET "/api/security_ai_assistant/anonymization_fields/_find?per_page=1000"
  ok || { warn "Anonymization fields not available (HTTP $HTTP_STATUS): run Attack Discovery from the UI."; return 1; }
  local fields; fields=$(printf '%s' "$BODY" | jq -c '.data // []')
  local req; req=$(jq -nc --arg idx "$AIDX" --arg c "$LLM_CONNECTOR_ID" --arg t "$atype" --argjson f "$fields" '{
    alertsIndexPattern: $idx, anonymizationFields: $f, replacements: {}, size: 100,
    start: "now-24h", end: "now", subAction: "invokeAI",
    apiConfig: { connectorId: $c, actionTypeId: $t } }')
  kb POST "/api/attack_discovery/_generate" "$req"
  ok || { warn "Attack Discovery was not started (HTTP $HTTP_STATUS): $(printf '%s' "$BODY" | head -c 300). Run it from the UI."; return 1; }
  local id; id=$(printf '%s' "$BODY" | jq -r '.execution_uuid // empty')
  [ -n "$id" ] || { warn "No execution id returned: run Attack Discovery from the UI."; return 1; }
  log "Generation started ($id), waiting for the result (up to 5 minutes)"
  local i st n
  for i in $(seq 1 60); do
    sleep 5
    kb GET "/api/attack_discovery/generations/$id"; ok || continue
    st=$(printf '%s' "$BODY" | jq -r '.generation.status // empty')
    case "$st" in
      succeeded|failed|canceled|dismissed) break ;;
    esac
  done
  case "$st" in
    succeeded)
      n=$(printf '%s' "$BODY" | jq -r '(.data // []) | length')
      log "Attack Discovery completed: $n attack(s) found"
      printf '%s' "$BODY" | jq -r '(.data // [])[] | "  - \(.title // .alert_ids // "attack")"' 2>/dev/null || true
      log "Security > Attack Discovery: $KIBANA_URL$KB_PREFIX/app/security/attacks" ;;
    "") warn "Attack Discovery is still running or the status is unknown: check Security > Attack Discovery."; return 1 ;;
    *)  warn "Attack Discovery ended with status '$st': $(printf '%s' "$BODY" | jq -r '.generation.reason // empty' | head -c 300)"; return 1 ;;
  esac
}

# ---------------------------------------------------------------- cleanup
security_cleanup() {
  [ $# -eq 0 ] || die "cleanup takes no options: it removes everything"
  log "wf-sec"
  del "agent wf-sec-hunter" "/api/agent_builder/agents/wf-sec-hunter"
  for t in wf-sec-esql-enrich-indicator wf-sec-aitool-open-case wf-sec-aitool-isolate-host; do del "tool $t" "/api/agent_builder/tools/$t"; done
  del_workflows wf-sec-attack-confirm wf-sec-aitool-open-case wf-sec-aitool-isolate-host wf-sec-aitool-isolate-approval
  del_cases wf-sec
  es DELETE "/wf-sec-threat-intel?ignore_unavailable=true"; log " index wf-sec-threat-intel -> HTTP $HTTP_STATUS"
  security_data --cleanup
  log "Cleanup complete"
}

security_main() {
  local cmd="$1"; shift
  case "$cmd" in
    setup)   security_setup ;;
    data)    security_data "$@" ;;
    discover) security_discover ;;
    cleanup) security_cleanup "$@" ;;
    *) die "Usage: ./demo.sh security [setup|data [--noise] [--no-discovery] [--cleanup]|discover|cleanup]" ;;
  esac
}
