# Elastic Workflows in Action

Three ready-to-run demos of [Elastic Workflows](https://www.elastic.co/docs/explore-analyze/workflows) (the Kibana automation engine) for **Search**, **Observability** and **Security**. Each combines a deterministic step, an AI step (Agent Builder or `ai.prompt`) and a human check, and every run is traced in the execution history.

| Scenario | What you see | What it uses | Script |
|---|---|---|---|
| **Search** | A search with no results that, after the workflow and an approval, returns results | Synonyms set, `ai.prompt`, `waitForApproval`, sample store in Docker | `./demo.sh search` |
| **Observability** | A degraded microservice becomes an alert, a diagnosis and an open case, with no dashboard | OpenTelemetry Demo (Docker), ES\|QL rule, SRE agent, cases, email | `./demo.sh o11y` |
| **Security** | You hand an Attack Discovery to a hunting agent: enrichment, case, host isolation with approval, report by email | Attack Discovery, synthetic alerts, local threat intel, workflow tools, cases, email | `./demo.sh security` |

**You need:** Elastic **9.6** (Enterprise license or Cloud trial) with Workflows enabled, a cluster you can wipe (never production), an email address for the notifications, a default AI connector (all three demos use an LLM), and Docker + git + make for Search and Observability (Security needs no Docker). **First time? Start with Search**: about 10 minutes, no OTLP endpoint.

## Contents
[Quick start](#quick-start) · [Requirements](#requirements) · [Configuration](#configuration) · [Search](#search) · [Observability](#observability) · [Security](#security) · [Commands](#command-reference) · [Troubleshooting](#troubleshooting) · [Cleanup](#cleanup) · [Reference](#reference) · [Learn more](#learn-more) · [License](#license)

## Quick start
The scripts create and delete indices, workflows, agents, tools, rules and cases in the cluster you point them to. The first setup takes a few minutes, mostly to pull Docker images.

**1. Get the code**
```bash
git clone https://github.com/mauiroma/elastic-workflows-in-action.git
cd elastic-workflows-in-action
chmod +x demo.sh
cp config.env.example config.env
chmod 600 config.env        # it will hold credentials
```

**2. Get a cluster** (one option)
- **A, your own:** set `ES_URL`, `KIBANA_URL`, `ES_API_KEY` in `config.env` (plus `OTLP_ENDPOINT` for Observability). See [Configuration](#configuration).
- **B, new Elastic Cloud cluster with Terraform:** set `EC_API_KEY` in `config.env`, then `./demo.sh cluster up`. It fills in the four variables above. The deployment is billable (a trial is enough): `./demo.sh cluster down` removes it. See [Create the cluster](#create-the-cluster-optional).

**3. Set `NOTIFY_EMAIL_TO`** in `config.env`. All notifications are emails through the prebuilt Elastic Cloud SMTP connector; `setup` stops if it is empty. See [Notifications](#notifications-email).

**4. Set up**
```bash
./demo.sh search setup      # or: o11y, security, all
```
`all` needs Docker, git, make and `OTLP_ENDPOINT`. `setup` is idempotent: running it again restores the initial state.

**5. Start the scenario.** Search is ready after `setup`. The other two need one more command:
```bash
./demo.sh o11y degrade java-ad    # wait 2-3 min after setup (check: ./demo.sh o11y status); degrades the ad service, the rule fires (restore: degrade off)
./demo.sh security data           # loads the attack data; Attack Discovery is run by hand
```
Then follow [Search](#search), [Observability](#observability) or [Security](#security). Results arrive by email and in Kibana.

**6. Clean up:** `./demo.sh all cleanup` (and `./demo.sh cluster down` for Option B).

## Requirements
Run the scripts from your laptop or a VM (they only talk to Elastic over HTTPS). Search and Observability start Docker containers: on a VM plan for about 6 GB of free RAM. The apps listen on ports 18080 (Search) and 8080 (Observability); the `localhost` links work only on the machine running Docker, so from your laptop open a tunnel: `ssh -L 18080:localhost:18080 -L 8080:localhost:8080 <vm>`.

| Tool | Needed for |
|---|---|
| bash, curl, jq, awk, sed | All demos (`jq` is missing on some systems) |
| Docker (compose v2), git, make | Search app, Observability demo |
| Terraform 1.3+ | `./demo.sh cluster` only |

```bash
# macOS
brew install jq git make terraform && brew install --cask docker

# Debian / Ubuntu
sudo apt update && sudo apt install -y curl jq git make gawk
curl -fsSL https://get.docker.com | sudo sh && sudo usermod -aG docker "$USER"   # log out and in
# Terraform: https://developer.hashicorp.com/terraform/install
```

**Cluster**
- **Elastic 9.6**, Enterprise license or Cloud trial (`waitForApproval` is in Technical Preview).
- **Workflows enabled:** Stack Management > Advanced Settings > enable *Elastic Workflows* (`workflows:ui:enabled`). `cluster up` does it for you.
- **A default AI connector:** the `ai.prompt` and `ai.agent` steps and Attack Discovery use it. If you have none, add one in Stack Management > Connectors and set it as default (Advanced Settings or the connector selector in Kibana).
- **Kibana space:** the default one. For another, create it first and set `KIBANA_SPACE`. Connectors, workflows, agents, tools, rules and cases live in the space; indices, synonyms sets and pipelines are cluster-level.

## Configuration
`config.env` is the only config file (it holds credentials: keep permissions at 600, never commit it).

| Variable | Meaning |
|---|---|
| `ES_URL`, `KIBANA_URL` | Endpoints without trailing slash (Cloud console > your deployment). |
| `ES_API_KEY` | Key used by all scripts, and by the Observability demo to send OTLP data. Create it in Stack Management > API keys with the user you use in the demo: it needs to manage indices, Kibana objects and Agent Builder, and to write to the OTLP endpoint. |
| `OTLP_ENDPOINT` | Managed OTLP endpoint (not APM Server), Observability only. Kibana > Add data > OpenTelemetry, or Cloud console > Managed OTLP endpoint. |
| `NOTIFY_EMAIL_TO` | **Required.** Recipient of the notification emails. |
| `SMTP_CONNECTOR_ID` | Email connector ID (default `elastic-cloud-email`). Set it if your cluster has no prebuilt one: create an email connector in Stack Management > Connectors. |
| `KIBANA_SPACE` | Space for the demo objects (default: the default space; it must already exist). |
| `APP_PORT` | Search app port (default `18080`). |
| `OTEL_DEMO_DIR`, `OTEL_DEMO_REF` | Where and which ref of the OpenTelemetry Demo to clone (default `~/opentelemetry-demo`, `main`). |
| `CLUSTER_NAME`, `EC_API_KEY` | Only for `./demo.sh cluster`: deployment name (default `workflow-demo`) and Cloud API key with the Deployment role. |

With Option B, `cluster up` writes `ES_URL`, `KIBANA_URL`, `ES_API_KEY` and `OTLP_ENDPOINT` for you.

## Search
**The story:** shoppers search for "sneakers" and find nothing, because the catalog says "trainers". The workflow finds the searches with no results, the AI proposes synonyms, a person approves them, and the same search now works without reindexing.

![Search flow: zero results, find the gaps, AI proposes, human approves, fix applied](img/Search.png)

1. `./demo.sh search setup`: creates indices, synonyms set, pipeline, the `wf-search-zero-results-fix` workflow and the sample store, then checks that "sneakers" gives 0 results.
2. Open the Northline store on `http://localhost:18080` and search `sneakers`: 0 results. The app logs the search in `wf-search-logs`.
3. Kibana > Workflows > `wf-search-zero-results-fix` > Play. The AI proposes the synonyms and the execution pauses (*waiting for approval*): open it and click approve. A confirmation email follows.
4. The rules appear in the app's "Behind the scenes" panel and the app repeats the search: `sneakers` now returns the trainers.
5. Start over: `./demo.sh search reset`. Finish: `./demo.sh search cleanup` (also removes the app container).

The app uses `ES_URL` and `ES_API_KEY` from `config.env` (the key stays in the container). Details: [docs/search-app.md](docs/search-app.md).

## Observability
**The story:** a web store (Node.js frontend; Java, .NET and Python services) sends telemetry to Elastic. The Java `ad` service starts failing; an ES|QL rule starts a workflow, which hands the alert to an SRE agent. The agent finds the service, when it started and the impact on the frontend; the workflow opens a case and notifies the team. Nobody opens a dashboard.

![Observability flow: service degrades, alert fires, workflow starts, agent investigates, act](img/O11y.png)

1. `./demo.sh o11y setup`: creates the `wf-o11y-ms-sre` agent, the workflow and the rule (enabled, with a "Run Workflow" action to `wf-o11y-ms-degradation-triage`), and starts the app (clones the OpenTelemetry Demo, connects its Collector to Elastic).
2. After 2-3 minutes, `./demo.sh o11y status` must list all the services. The store is on `http://localhost:8080`.
3. `./demo.sh o11y degrade java-ad`. The rule runs every minute; within a few minutes the workflow runs (Workflows > Executions), the case appears in Observability > Cases and the email arrives.
4. `./demo.sh o11y degrade off` restores the service and closes the demo's cases. Finish: `./demo.sh o11y cleanup` (also removes the app).

Other `degrade` scenarios: `dotnet-cart` (the rule may not fire), `python-recommendation` (slow memory leak). The generated `otelcol-config-extras.yml` contains the API key: do not commit it.

**The agent `wf-o11y-ms-sre`** plays a senior SRE for the web store and is called by the workflow with the alert as input.
- **Tools:** only platform ones, to write and run ES|QL and inspect mappings (`generate_esql`, `execute_esql`, `get_index_mapping`, `index_explorer`). It cannot change anything.
- **Method:** compare the last 10 minutes with the previous 30 for every service; find the failing operation; check the impact on callers, starting from the frontend; find when it started (1-minute buckets); read the errors in the logs.
- **Output:** a verdict (healthy, degraded, unhealthy) naming the service and language, without guessing causes no signal measured. The workflow asks for a structured answer (root cause, confidence, suggested action, target host), then opens the case and notifies.

## Security
**The story:** among many alerts, Attack Discovery recognizes some as one attack. You run the `wf-sec-attack-analyzer` workflow by hand on it. There is no rigid playbook: a hunting agent enriches the indicators, opens the case and asks to isolate the host, which needs human approval.

![Security flow: correlate, trigger, investigate, enrich, respond](img/Security.png)

**Needs:** a default AI connector (Attack Discovery uses it). `data` creates the alerts index if missing (it can take a minute).

**Attack data.** `./demo.sh security data` loads synthetic alerts and endpoint events for 10 attack chains (ransomware, exfiltration, brute force, web shell, Active Directory, critical, cloud breach, phishing, business email compromise, container pivot) over the last 12 hours, on on-prem VMware hosts, linked to real prebuilt rules. Some chains are one campaign across several hosts. Details and flags: [docs/security-data.md](docs/security-data.md).

1. `./demo.sh security setup`: creates the `wf-sec-threat-intel` index, the `wf-sec-attack-analyzer` workflow, 3 supporting workflows (`wf-sec-aitool-open-case`, `wf-sec-aitool-isolate-host`, `wf-sec-aitool-isolate-approval`), 3 agent tools and the `wf-sec-hunter` agent. No data yet.
2. `./demo.sh security data`: loads the `ransomware` chain by default (14 events, 6 alerts, host `app-staging-03`, user `dave`). For a richer scenario use `--chains all` (10 chains, 48 alerts) and `--noise-alerts N` (N unrelated alerts).
3. Security > Attack Discovery: run it by hand (default AI connector, last 24 hours). It should group the `app-staging-03` alerts into one attack (with `--chains all`, one attack per campaign).
4. On the attack, open the **Take action** menu > **Run workflow** > **Attack Analyzer** (id `wf-sec-attack-analyzer`).
5. Follow the execution in Workflows. The case appears in Security > Cases. You receive three emails:

   | # | Email | When | What you do |
   |---|---|---|---|
   | 1 | Approval request | As soon as the agent asks for isolation | Open the link and click **Isolate** or **Decline** within 10 minutes (or use the `wf-sec-aitool-isolate-approval` execution in Workflows). |
   | 2 | Final report | When `wf-sec-attack-analyzer` ends | Read the summary and links; "Human actions required" flags a pending isolation. |
   | 3 | Isolation outcome | After your decision or the timeout | Nothing: approved, declined or no decision. |
6. Finish: `./demo.sh security cleanup`.

**How it fits together**
1. You run `wf-sec-attack-analyzer`; it calls the `wf-sec-hunter` agent and emails the final report.
2. The agent calls its tools. Two are workflows: `wf-sec-aitool-open-case` (returns `case_url`) and `wf-sec-aitool-isolate-host`.
3. `wf-sec-aitool-isolate-host` starts `wf-sec-aitool-isolate-approval` in the background and returns `pending_approval` at once, so neither the agent nor `wf-sec-attack-analyzer` waits for the human.
4. `wf-sec-aitool-isolate-approval` sends the approval request, waits up to 10 minutes for Isolate or Decline, and emails the outcome.

**The agent `wf-sec-hunter`** plays a SOC threat hunter. Unlike the Observability agent it can act, through workflow tools; isolation still waits for a human.
- **Tools:** ES|QL tool `wf-sec-esql-enrich-indicator` (threat intel lookup), workflow tools `wf-sec-aitool-open-case` and `wf-sec-aitool-isolate-host`, plus platform ES|QL tools for related activity on the hosts.
- **Method:** look up every external IP and suspicious file name; search related activity on the affected hosts; decide if the attack is confirmed; if so, open the case and, if the host is still active, request isolation.
- **Output:** a 5-line executive summary for the CISO, quoting the `case_url`.

## Command reference
```bash
./demo.sh all      [setup|cleanup]
./demo.sh search   [setup [--no-app]|reset|status|cleanup|app up|down|clean|logs|status]
./demo.sh o11y     [setup [--no-app]|status|degrade <scenario>|cleanup|app start|stop|status|clean]
./demo.sh security [setup|data [--chains ...] [--noise-alerts N] [--no-prebuilt] [--keep-prebuilt] [--cleanup]|cleanup]
./demo.sh cluster  [plan|up|status|down]       # only to create a cluster with Terraform
```
Without arguments, `./demo.sh` prints its help. `--no-app` creates only the Elastic objects. Ports: Search app `http://localhost:18080` (`APP_PORT`), Observability store `http://localhost:8080`.

## Troubleshooting
| Symptom | What to check |
|---|---|
| `Set ES_URL / KIBANA_URL / ES_API_KEY in config.env` | `config.env` is missing or incomplete. |
| `set NOTIFY_EMAIL_TO in config.env` | Set the recipient (Quick start, step 3). |
| `index ... already exists (HTTP 400)` | Leftovers from a previous run: `cleanup` of that demo, then `setup`. |
| `SMTP connector ... not found` | No prebuilt email connector: create one and set `SMTP_CONNECTOR_ID`. |
| An AI step fails (`ai.prompt`, `ai.agent`) | Check that a default AI connector is set (Advanced settings or the connector selector in Kibana) and enabled. |
| No Workflows menu in Kibana | Check the version and `workflows:ui:enabled` in Advanced Settings. |
| 401 / 403 from the scripts | `ES_API_KEY` is wrong, expired or lacks privileges: create a new one. |
| `docker: Cannot connect to the Docker daemon` | Start Docker, run `setup` again. |
| Search: port already in use | Set `APP_PORT`, then `./demo.sh search app up`. |
| Observability: no services after `setup` | Wait 2-3 minutes, run `./demo.sh o11y status`; check `OTLP_ENDPOINT` and that `ES_API_KEY` can write data. |
| Observability: the rule does not fire | Check `./demo.sh o11y status` lists the services and that `degrade java-ad` ran; open the rule `wf-o11y-ms-service-degradation` and check its last run. Allow up to 5 minutes. |
| Observability: the rule fires but no workflow runs | Check the rule has the "Run Workflow" action to `wf-o11y-ms-degradation-triage`; if the script said Kibana refused it, add it by hand. |
| Security: the alerts index does not exist | Open Security > Alerts once in the space, then run `./demo.sh security data` again. |
| Security: Attack Discovery finds nothing or does not group the alerts | Check the AI connector selected in Attack Discovery and that the time range covers the last 12 hours. Then run `./demo.sh security data --chains all` and try again. |

## Cleanup
`./demo.sh all cleanup`, or `search|o11y|security cleanup` for one demo. `cleanup` takes no options and always removes everything.
- Removes workflows, rule, agents, tools, indices, synonyms set, pipelines and cases tagged `wf-search`, `wf-o11y`, `wf-sec`.
- Removes the app containers (with volumes and images) and restores the feature flags. `~/opentelemetry-demo` is deleted only if `demo.sh` cloned it.
- Security: also removes the alerts and events loaded by `data`. Attack Discovery results already generated stay in Kibana.
- Destroy the Cloud deployment: `./demo.sh cluster down`.

## Reference

### Create the cluster (optional)
`./demo.sh cluster` creates an Elastic Cloud Hosted deployment with Terraform (provider `elastic/ec`, files in `terraform/`).

Once: create an account at [cloud.elastic.co](https://cloud.elastic.co) (a trial is enough); in Organization > API keys create a key with the **Deployment** role on all deployments (shown only once); put it in `config.env` as `EC_API_KEY`; install [Terraform](https://developer.hashicorp.com/terraform/install) 1.3+.

```bash
./demo.sh cluster plan      # preview
./demo.sh cluster up        # deployment (ES + Kibana + Integrations Server) and API key; updates config.env
./demo.sh cluster status    # Terraform endpoints
./demo.sh cluster down      # destroys the deployment (asks for confirmation)
```
- Name: `CLUSTER_NAME`. Region, hardware profile, version and sizes: `terraform/terraform.tfvars` (copied from `terraform.tfvars.example` on first run).
- `up` writes `ES_URL`, `KIBANA_URL`, `ES_API_KEY` (admin privileges, also used for OTLP) and `OTLP_ENDPOINT`, and tries to enable the Workflows UI. If it cannot find the OTLP endpoint it warns: copy it from the Cloud console.
- `NOTIFY_EMAIL_TO` stays manual: `up` only adds an empty line.

### Notifications: email
All notifications use the prebuilt Elastic Cloud SMTP connector (`Elastic-Cloud-SMTP`, ID `elastic-cloud-email`); the scripts only check that it exists. The recipient is `NOTIFY_EMAIL_TO`.

In the workflow YAMLs the email steps are plain `type: email` steps with `to` and `subject` written in the step (Liquid allowed). At deploy time (`render_yaml` in `lib/es.sh`) three placeholders are replaced: `__SMTP_CONNECTOR__`, `__NOTIFY_EMAIL_TO__` and `__KIBANA_BASE__` (`KIBANA_URL`, plus `/s/<space>` if `KIBANA_SPACE` is set). Messages are plain text, links written as `label: url`. After changing `NOTIFY_EMAIL_TO` or any URL, run `setup` again: deployed workflows keep the old values.

| Demo | Message | Content |
|---|---|---|
| Observability | diagnosis outcome | links to the alert and the case |
| Security | approval request and outcome (`wf-sec-aitool-isolate-approval`) | before the approval: link to the execution where you click Isolate or Decline (`waitForApproval` has no email channel, only Slack); after: approved, declined or no decision |
| Security | final report (`wf-sec-attack-analyzer`) | agent summary (case, isolation status `pending_approval` or `not_requested`), links to Attack Discovery, alerts and case, and a "Human actions required" line |

### Objects created
Objects live in the default space (or `KIBANA_SPACE`). "When": the command that creates it; `runtime` = created while the demo runs; `manual` = you do it in the UI.

#### Search (`./demo.sh search setup`)
| Object | Name / ID | Details | When |
|---|---|---|---|
| Ingest pipeline | `wf-search-set-timestamp` | sets `@timestamp` at indexing | setup |
| Synonyms set | `wf-search-product-synonyms` | starts with the `seed` rule only (`tee, t-shirt`) | setup |
| Index | `wf-search-products` | 81 products from `search-app/products.json`, updateable `synonym_graph` analyzer | setup |
| Index | `wf-search-logs` | 7 simulated searches; the app adds the ones from its search bar | setup, reset, runtime |
| Workflow | `wf-search-zero-results-fix` | manual trigger; ES\|QL, `ai.prompt`, `waitForApproval`, notification | setup |
| Synonym rules | one per proposed term | added after approval; `reset` removes them | runtime |
| Container app | `wf-search-app` | search bar on `http://localhost:APP_PORT`; touches only `wf-search-*` objects | `app up` |

#### Observability (`./demo.sh o11y setup`)
| Object | Name / ID | Details | When |
|---|---|---|---|
| Agent | `wf-o11y-ms-sre` | SRE for the web store; ES\|QL and platform mapping tools | setup |
| Workflow | `wf-o11y-ms-degradation-triage` | `alert` trigger; agent, `cases.createCase`, notification | setup |
| Alerting rule | `wf-o11y-ms-service-degradation` | `.es-query` ES\|QL, every 1m, errors > 5% with at least 20 requests; enabled | setup |
| "Run Workflow" action | to `wf-o11y-ms-degradation-triage` | one run per alert; if Kibana refuses it, the script says so and you add it by hand | setup |
| Case | `[<service>] <rule>: microservice degradation` | severity high | runtime |
| OpenTelemetry Demo | `~/opentelemetry-demo` | clone, `otelcol-config-extras.yml` (contains the API key), containers | `app start` |
| flagd feature flags | `adFailure`, `adHighCpu`, ... | set by `degrade <scenario>`, restored by `degrade off` | runtime |

#### Security (`./demo.sh security setup`)
| Object | Name / ID | Details | When |
|---|---|---|---|
| Index | `wf-sec-threat-intel` | local fake threat intel (no key or network): 4 indicators. `203.0.113.42` (C2) and `beacon.exe` (implant) are malicious and match the attack; `198.51.100.5` is suspicious, `192.0.2.10` benign. To use a real feed, replace the lookup tool with a workflow that makes an HTTP call | setup |
| Tool (ES\|QL) | `wf-sec-esql-enrich-indicator` | indicator lookup | setup |
| Workflow + tool | `wf-sec-aitool-open-case` | opens a high-severity case; returns `case_id`, `case_url` | setup |
| Workflow + tool | `wf-sec-aitool-isolate-host` | starts the approval workflow with `workflow.executeAsync`; returns `pending_approval` at once | setup |
| Workflow | `wf-sec-aitool-isolate-approval` | approval email, `waitForApproval` (10 min), isolation (demo log only), outcome email | setup |
| Workflow | `wf-sec-attack-analyzer` (shown as **Attack Analyzer**) | `manual` trigger; `wf-sec-hunter` with structured output (confirmed, summary, host, case_id, case_url, isolation_status), final email | setup |
| Agent | `wf-sec-hunter` | the 3 tools above plus platform ES\|QL tools | setup |
| Alerts and events | `.alerts-security.alerts-<space>` | the loaded attack chains (default: ransomware on `app-staging-03`, user `dave`) | `data` |
| Attack Discovery run | the attack found in the alerts | Security > Attack Discovery | manual |
| "Run workflow" action | on the attack (**Take action** menu), to **Attack Analyzer** | from the UI | manual |
| Case | title chosen by the agent | severity high | runtime |

### Naming and labels
Every object has its demo prefix (`wf-search`, `wf-o11y`, `wf-sec`) and label (`search`, `o11y`, `security`), which `cleanup` uses to find it. Where the label lives: workflows, rules, cases and tools in `tags`; agents in `labels`; indices and pipelines in `_meta.labels`. Synonyms sets have no label: recognize them by the name `wf-search-product-synonyms`.

## Learn more
Elastic blogs on Search, Security and Observability:
- [Search Labs](https://www.elastic.co/search-labs/blog)
- [Security Labs](https://www.elastic.co/security-labs/blog)
- [Observability Labs](https://www.elastic.co/observability-labs/blog)

## License
Released under the [Apache License 2.0](LICENSE). Copyright 2026 Maurizio Romani.

This is a personal project, not an official Elastic product and not supported by Elastic. Elastic, Elasticsearch, Kibana and related names are trademarks of Elasticsearch B.V.
