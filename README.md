# Elastic Workflows in Action

A ready-to-run environment to see **Elastic Workflows in action**, for anyone who wants to try it hands-on. It offers three scenarios for **Search**, **Observability** and **Security**. Each one combines a deterministic step, an AI step (Elastic Agent Builder or `ai.prompt`) and a human check, with a trace of every run in the execution history.

| Scenario | What you see | What it uses | Script |
|---|---|---|---|
| **Search** | A search with no results that, after the workflow and an approval, returns results | Synonyms set, `ai.prompt`, `waitForApproval`, LLM connector, a sample store in Docker | `./demo.sh search` |
| **Observability** | A degraded microservice that becomes an alert, a diagnosis and an open case, without opening a dashboard | OpenTelemetry Demo (Docker), ES\|QL alerting rule, custom SRE agent, cases, email | `./demo.sh o11y` |
| **Security** | Attack Discovery that starts a hunting agent: enrichment, case, host isolation with approval, report by email | Attack Discovery, synthetic attack alerts, local threat intelligence, agent tools backed by workflows, cases, email | `./demo.sh security` |

Everything is provisioned with Bash, curl, jq and awk, and the cluster itself can be created with Terraform.

## Contents
- [Quick start](#quick-start)
- [Requirements](#requirements)
- [Configuration](#configuration)
- [The demos](#the-demos): [Search](#search), [Observability](#observability), [Security](#security)
- [Command reference](#command-reference)
- [Troubleshooting](#troubleshooting)
- [Cleanup](#cleanup)
- [Reference](#reference): [Create the cluster](#create-the-cluster-optional), [Notifications](#notifications-email), [Objects created](#objects-created), [Naming and labels](#naming-and-labels)
- [License](#license)

## Quick start
**Before you start.** The scripts create and delete objects (indices, workflows, agents, tools, rules, cases) in the cluster you point them to: use a demo or trial cluster, never production. Elastic Workflows is a recent feature (some steps are in Technical Preview): see the version in [Requirements](#requirements). The first setup takes a few minutes, mostly to download the Docker images of the Search and Observability apps.

**1. Get the code**
```bash
git clone https://github.com/mauiroma/elastic-workflows-in-action.git
cd elastic-workflows-in-action
chmod +x demo.sh                     # some synced folders do not preserve the executable bit
cp config.env.example config.env
```

**2. Get an Elastic cluster** (choose **one** option, then go to step 3)
- **Option A, your own cluster:** set `ES_URL`, `KIBANA_URL` and `ES_API_KEY` in `config.env` (plus `OTLP_ENDPOINT` for Observability). See [Configuration](#configuration).
- **Option B, a new Elastic Cloud cluster created with Terraform:** set `EC_API_KEY` (Elastic Cloud API key) in `config.env`, and `CLUSTER_NAME` if you like, then run `./demo.sh cluster up`. It writes `ES_URL`, `KIBANA_URL`, `ES_API_KEY` and `OTLP_ENDPOINT` in `config.env` for you. This creates a billable deployment (a trial is enough): remove it at the end with `./demo.sh cluster down`. Details in [Create the cluster](#create-the-cluster-optional).

**3. Set the recipient of the emails** (both options). Put your address in `NOTIFY_EMAIL_TO` in `config.env`: all the notifications are emails, sent through the prebuilt Elastic Cloud SMTP connector. `setup` stops if it is empty. See [Notifications](#notifications-email).

**4. Set up the demos**
```bash
./demo.sh all setup                  # the three demos, apps included
```
`all` needs Docker, git, make and `OTLP_ENDPOINT`. To try a single demo, run only its setup, for example `./demo.sh security setup` (no Docker needed). `setup` is idempotent: running it again brings the demo back to its initial state.

**5. Start the scenarios.** Search is ready after `setup`. Observability and Security need one more command each, because their `setup` creates the objects but produces no data or incident:
```bash
./demo.sh o11y degrade java-ad       # degrades the ad service; the rule fires and the workflow starts (restore: degrade off)
./demo.sh security data              # loads the attack data and runs Attack Discovery
```
Then follow the steps of each demo: [Search](#search), [Observability](#observability), [Security](#security). The results arrive by email (`NOTIFY_EMAIL_TO`) and in Kibana.

**6. Clean up:** `./demo.sh all cleanup` (and `./demo.sh cluster down` for a cluster created with Option B).

All the commands are listed in the [Command reference](#command-reference); `./demo.sh` without arguments prints its help.

## Requirements

**Where to run it.** The scripts only talk to Elastic over HTTPS, so you can run them from your own laptop. If you prefer, use a VM or a cloud instance (for example a small Linux VM on any cloud provider). The Search and Observability demos start Docker containers, so on a VM plan for about 6 GB of free RAM and open the ports you want to reach from your browser.

**Tools to install first:**

| Tool | Needed for | Notes |
|---|---|---|
| bash, curl, jq, awk, sed | All demos | Preinstalled on macOS and most Linux distributions, except `jq` on some. |
| Docker (compose v2) | Search app, Observability demo | The Observability demo also needs git and make. |
| Terraform 1.3+ | `./demo.sh cluster` only | Optional: only to create the cluster. |

Install commands:

```bash
# macOS (Homebrew)
brew install jq git make terraform
brew install --cask docker          # Docker Desktop, includes compose v2

# Debian / Ubuntu
sudo apt update && sudo apt install -y curl jq git make gawk
curl -fsSL https://get.docker.com | sudo sh   # Docker Engine + compose v2
sudo usermod -aG docker "$USER"               # log out and in again
# Terraform: https://developer.hashicorp.com/terraform/install
```

Check that everything is in place:

```bash
bash --version | head -1; curl --version | head -1; jq --version
docker compose version; git --version; make --version | head -1
terraform version        # only for ./demo.sh cluster
```

### Elastic cluster

You can use your own cluster, or create a dedicated one: see [Create the cluster](#create-the-cluster-optional).

- **Elastic 9.5 or later** (9.6 recommended), Enterprise license or Elastic Cloud trial, with Workflows enabled in Kibana. `waitForApproval` is in Technical Preview since 9.5. If the Workflows menu does not appear, check `workflows:ui:enabled` in Advanced Settings.
- **LLM connector:** the Elastic platform connector (EIS), `.anthropic-claude-5.5-sonnet-chat_completion`. It is preconfigured: the scripts never create it, they only check that it exists (`LLM_CONNECTOR_ID`).
- **Elastic Cloud API key**, only to create the cluster with `./demo.sh cluster`.
- **Kibana space:** the default one. To use another, create it first and set `KIBANA_SPACE`. Connectors, workflows, agents, tools, rules and cases live in the space; indices, synonyms sets and pipelines are cluster-level.

## Configuration
`config.env` is the only config file. Copy `config.env.example` to `config.env` (permissions 600; it holds credentials: never commit or share it).

**Required** (`OTLP_ENDPOINT` only for Observability)

| Variable | Meaning | How to get it |
|---|---|---|
| `ES_URL` | Elasticsearch endpoint, without a trailing slash. | Own cluster: Cloud console > your deployment > Elasticsearch endpoint, or the URL of your self-managed node. New cluster: written automatically by `./demo.sh cluster up`. |
| `KIBANA_URL` | Kibana endpoint, without a trailing slash. | Own cluster: Cloud console > your deployment > Kibana endpoint (the URL you open in the browser). New cluster: written automatically by `./demo.sh cluster up`. |
| `ES_API_KEY` | API key used by all the scripts. The Observability demo uses it too, to send the OpenTelemetry data to `OTLP_ENDPOINT`: there is no separate OTLP key. | Own cluster: Kibana > Stack Management > API keys, created with the same user you use in the demo (the key inherits that user's privileges: it must be able to manage indices, Kibana objects and Agent Builder, and to write data to the OTLP endpoint). New cluster: created and written automatically by `./demo.sh cluster up`. |
| `OTLP_ENDPOINT` | Managed OTLP endpoint (not APM Server). Needed only by the Observability demo. | Own cluster: Kibana > Add data > OpenTelemetry, or Cloud console > your deployment > Managed OTLP endpoint. New cluster: written automatically by `./demo.sh cluster up`. |

**Notifications** (see [Notifications](#notifications-email))

| Variable | Meaning | How to get it |
|---|---|---|
| `NOTIFY_EMAIL_TO` | Recipient of the notification emails. Required: `setup` stops if it is empty. | You choose it: your email address. With `cluster up` an empty `NOTIFY_EMAIL_TO=""` line is added for you to fill in. |
| `SMTP_CONNECTOR_ID` | Optional override of the prebuilt email connector ID (default `elastic-cloud-email`). | Change it if the ID in your space differs, or if your cluster has no prebuilt one: create an email connector in Stack Management > Connectors and use its ID. |

**Optional**

| Variable | Meaning | How to get it |
|---|---|---|
| `KIBANA_SPACE` | Kibana space for connectors, workflows, agents, rules and cases. Empty = default space. | A non-default space must already exist. |
| `LLM_CONNECTOR_ID` | ID of the Elastic platform LLM connector (EIS). Default `.anthropic-claude-5.5-sonnet-chat_completion`. | Change it only if the connector has another ID in your space (Stack Management > Connectors). If the ID does not exist, the scripts look it up by name, warn, and substitute it in the workflow YAMLs. |
| `OTEL_DEMO_DIR` | Folder where the OpenTelemetry Demo is cloned (default `~/opentelemetry-demo`). | Optional, set by you. |
| `OTEL_DEMO_REF` | Git ref of the OpenTelemetry Demo to use (default `main`). | Optional, set by you. |
| `APP_PORT` | Port of the Search app on your computer (default `18080`). | Optional, set by you. |
| `CLUSTER_NAME` | Name of the Elastic Cloud deployment to create (default `workflow-demo`). Only for `./demo.sh cluster`. | Choose any name. Not needed with your own cluster. |
| `EC_API_KEY` | Elastic Cloud API key with the Deployment role. Only for `./demo.sh cluster`. | Cloud console > Organization > API keys. Not needed with your own cluster. |

## The demos

### Search
**The story:** shoppers search for "sneakers" and find nothing, because the catalog says "trainers". The workflow finds the terms with no results, the AI proposes the synonyms, a person approves them, and the same search now works, without reindexing. When a synonyms set is updated, Elasticsearch reloads the search analyzers of all the indices that use it.

![Search flow: zero results, find the gaps, AI proposes, human approves, fix applied](img/Search.png)

**Run it**
1. `./demo.sh search setup`: creates the indices, synonyms set, pipeline, the `wf-search-zero-results-fix` workflow and the sample store app, then checks that "sneakers" gives 0 results.
2. Open the app, the Northline sample store, on `http://localhost:18080` (81-item catalog in `search-app/products.json`) and search for `sneakers`: 0 results. The app logs the search in `wf-search-logs`, so the workflow finds it.
3. Kibana > Workflows > `wf-search-zero-results-fix` > Play. The AI proposes the synonyms and the execution pauses: open it in Workflows (status *waiting for approval*) and click the approve button to apply the rules. A confirmation email follows.
4. The rules appear in the app's "Behind the scenes" panel (the side panel that shows what the workflow does) and the app repeats the search by itself: now `sneakers` returns the trainers.
5. To start over: `./demo.sh search reset`.
6. When done: `./demo.sh search cleanup` (it also removes the app container).

The app uses `ES_URL` and `ES_API_KEY` from `config.env`; the key stays in the container. Details in [search-app/README.md](search-app/README.md).

### Observability
**The story:** a web store with a Node.js frontend and services in Java, .NET and Python sends its telemetry to Elastic. The Java `ad` service starts failing; an ES|QL rule notices and starts a workflow, which passes the alert to an SRE agent. The agent finds the service, the start of the degradation and the impact on the frontend, then the workflow opens a case and notifies the team. Nobody opens a dashboard.

![Observability flow: service degrades, alert fires, workflow starts, agent investigates, act](img/O11y.png)

**Run it**
1. `./demo.sh o11y setup`: creates the `wf-o11y-ms-sre` agent, the workflow and the rule (enabled, with the "Run Workflow" action to `wf-o11y-ms-degradation-triage`), and starts the application: it clones the OpenTelemetry Demo, connects the Collector to Elastic and starts the containers.
2. After 2-3 minutes: `./demo.sh o11y status`. All the services must appear. The web store is on `http://localhost:8080`.
3. `./demo.sh o11y degrade java-ad`: degrades the ad service (Java). The rule runs every minute, so within a few minutes it fires and the workflow runs: follow it in Workflows > Executions. The case is in Observability > Cases and the email arrives at `NOTIFY_EMAIL_TO`.
4. `./demo.sh o11y degrade off`: restores the service and closes the open cases of the demo.
5. When done: `./demo.sh o11y cleanup` (it also removes the app).

`degrade` scenarios: `java-ad` (recommended), `dotnet-cart` (the rule may not fire), `python-recommendation` (slow memory leak). The file `otelcol-config-extras.yml`, generated in the local clone, contains the API key: do not commit it.

**The agent: `wf-o11y-ms-sre` ("MS SRE")**
An Agent Builder agent that plays a senior SRE for the web store. It is created by `./demo.sh o11y setup` and called by the `wf-o11y-ms-degradation-triage` workflow with the alert as input.
- **Knows:** the services and their languages (frontend Node.js, ad Java, cart .NET, recommendation Python, and others), where traces, logs and service-to-service metrics live, and the OpenTelemetry field names to query.
- **Tools:** only the platform ones, to write and run ES|QL and inspect mappings (`generate_esql`, `execute_esql`, `get_index_mapping`, `index_explorer`). It has no tool that changes anything.
- **Method:** (1) compare the last 10 minutes with the previous 30 for every service (requests, p95 latency, error rate); (2) find the failing operation; (3) check the impact on the callers, starting from the frontend; (4) find when it started, in 1-minute buckets; (5) read the errors in the logs.
- **Output:** a verdict (healthy, degraded or unhealthy) naming the service and its language, without guessing causes that no signal measured. The workflow asks it for a structured answer (root cause, confidence, suggested action, target host), then opens the case and notifies.


### Security
**The story:** among many alerts, Attack Discovery recognizes some as a single attack. From that attack you run the `wf-sec-attack-confirm` workflow by hand ("Run workflow" action). The workflow holds no rigid playbook: it hands the attack to a hunting agent, which enriches the indicators, opens the case and asks for the host to be isolated, which requires human approval. The pattern follows the Elastic Security Labs article on the Chrysalis case.

![Security flow: correlate, trigger, investigate, enrich, respond](img/Security.png)


**Prerequisites:** the LLM connector (Attack Discovery uses it). The attack data is generated by `./demo.sh security data` itself, no extra files, and the script creates the space's alerts index if it is missing (it can take a minute).

**Run it**
1. `./demo.sh security setup`: creates the `wf-sec-threat-intel` index, the `wf-sec-attack-confirm` workflow, 3 supporting workflows (`wf-sec-aitool-open-case`, `wf-sec-aitool-isolate-host` and `wf-sec-aitool-isolate-approval`, which holds the approval), 3 agent tools (the ES|QL tool `wf-sec-esql-enrich-indicator` plus the first two workflows as tools) and the `wf-sec-hunter` agent. It loads no data: that is step 2.
2. `./demo.sh security data`: loads the attack data (14 endpoint events and 6 synthetic alerts for host `app-staging-03`, user `dave`). It then runs Attack Discovery by itself through the Kibana API and waits for the result (`--no-discovery` skips it). Use `--noise` to add noise alerts and `--cleanup` to remove the data.
3. Security > Attack Discovery: the attack is already there (the script ran it with the LLM connector). It should group the `app-staging-03` alerts into one attack. If the automatic run failed, the script says so: run it from the UI, or again with `./demo.sh security discover`.
4. On the attack found, run the action **Run workflow** > `wf-sec-attack-confirm` (manual trigger: no schedule or rule to create).
5. Follow the execution in Workflows: the agent calls the tools (indicator lookup, case, isolation request). The isolation tool returns at once and starts `wf-sec-aitool-isolate-approval` in the background, so `wf-sec-attack-confirm` finishes without waiting for the human. The case appears in Security > Cases. You receive three emails: the approval request (as soon as the agent asks for the isolation), the final report of the attack (with links and a "Human actions required" line) and, after your decision, the outcome of the isolation (approved, declined or no decision). To decide, open the link in the approval email (or the `wf-sec-aitool-isolate-approval` execution in Workflows) and click Isolate or Decline in Kibana (you have 10 minutes).
6. When done: `./demo.sh security cleanup`.

**The agent: `wf-sec-hunter` ("Hunter")**
An Agent Builder agent that plays a SOC threat hunter. It is created by `./demo.sh security setup` and called by the `wf-sec-attack-confirm` workflow with the attack as input. Unlike the Observability agent, it can act: its tools are workflows.
- **Tools:** the ES|QL tool `wf-sec-esql-enrich-indicator` (threat intel lookup) and the 2 workflow tools `wf-sec-aitool-open-case` (opens the case and returns `case_url`) and `wf-sec-aitool-isolate-host` (requests the isolation and returns `pending_approval` at once; the approval runs in the background), plus the platform ES|QL tools to search related activity on the affected hosts.
- **Method:** (1) look up every external IP and suspicious file name; (2) search related activity on the affected hosts; (3) decide whether the attack is confirmed; (4) if so, open the case and, if the host is still active, request isolation; the summary quotes the `case_url`.
- **Output:** a 5-line executive summary for the CISO.
- **Human in the loop:** the agent decides *what* to do, but isolation does not run until someone approves it.

**Who starts what**
1. You run `wf-sec-attack-confirm` from the attack (manual trigger). It calls the `wf-sec-hunter` agent and emails the final report.
2. The agent calls its tools. Two of them are workflows: `wf-sec-aitool-open-case` (opens the case) and `wf-sec-aitool-isolate-host` (requests the isolation).
3. `wf-sec-aitool-isolate-host` starts `wf-sec-aitool-isolate-approval` in the background and returns `pending_approval` at once. This is why the agent, and `wf-sec-attack-confirm`, never wait for the human.
4. `wf-sec-aitool-isolate-approval` sends the approval request, waits up to 10 minutes for Isolate or Decline, and emails the outcome.

## Command reference
Everything goes through one script, `./demo.sh <area> <command>`; without arguments (or with only `<area>`) it prints its help.

```bash
./demo.sh all      [setup|cleanup]                    # the three demos, in sequence
./demo.sh search   [setup [--no-app]|reset|status|cleanup|app up|down|clean|logs|status]
./demo.sh o11y     [setup [--no-app]|status|degrade <scenario>|cleanup|app start|stop|status|clean]
./demo.sh security [setup|data [--noise] [--no-discovery] [--cleanup]|discover|cleanup]
./demo.sh cluster  [plan|up|status|down]              # only to create a cluster with Terraform
```
- **Ports:** the Search app is on `http://localhost:18080` (`APP_PORT`), the Observability web store on `http://localhost:8080`.
- **`--no-app`:** with `setup` (also with `all`), it creates only the Elastic objects and leaves the apps alone.
- **`app` commands:** optional, for example to restart an app on its own.

## Troubleshooting
| Symptom | What to check |
|---|---|
| `Set ES_URL / KIBANA_URL / ES_API_KEY in config.env` | `config.env` does not exist or is incomplete: copy `config.env.example` and fill it in. |
| `set NOTIFY_EMAIL_TO in config.env` | `setup` needs the recipient of the emails: set `NOTIFY_EMAIL_TO` (see [Quick start](#quick-start), step 3). |
| `index ... already exists (HTTP 400)` | A previous run left objects behind: run the `cleanup` of that demo, then `setup` again. |
| `SMTP connector ... not found` | The cluster has no prebuilt email connector: create one and set `SMTP_CONNECTOR_ID` (see [Notifications](#notifications-email)). |
| `No LLM connector found` | Check the connector ID in Stack Management > Connectors and set `LLM_CONNECTOR_ID`. AI steps fail without it. |
| No Workflows menu in Kibana | Check the version and `workflows:ui:enabled` in Advanced Settings (see [Requirements](#requirements)). |
| Security: the alerts index does not exist | Open Security > Alerts once in the space, then run `./demo.sh security data` again. |
| Security: Attack Discovery found nothing, or the automatic run failed | Run `./demo.sh security discover`, or run it from Security > Attack Discovery. |
| Observability: no services after `setup` | Wait 2-3 minutes and run `./demo.sh o11y status`; check `OTLP_ENDPOINT` and that `ES_API_KEY` can write data. |
| 401 / 403 from the scripts | `ES_API_KEY` is wrong, expired or lacks privileges: create a new one (see [Configuration](#configuration)). |
| `docker: Cannot connect to the Docker daemon` | Start Docker, then run `setup` again. |
| Search app: port already in use | Set `APP_PORT` in `config.env` and run `./demo.sh search app up`. |

## Cleanup
`./demo.sh all cleanup`, or one command per demo: `./demo.sh search cleanup`, `./demo.sh o11y cleanup`, `./demo.sh security cleanup`.
- Each removes workflows, rule, agents, tools, indices, synonyms set, pipelines and cases with the prefixes and tags `wf-search`, `wf-o11y` and `wf-sec`. The synonyms set is deleted after the index that uses it.
- It stops and removes the app containers (volumes and images included) and restores the feature flags. `~/opentelemetry-demo` is deleted only if `demo.sh` cloned it.
- Security: it also removes the alerts and events loaded by `./demo.sh security data`. The Attack Discovery results already generated stay in Kibana (they are not demo objects you can delete from the script).
- `cleanup` takes no options: it always removes everything.
- To destroy the whole Cloud deployment: `./demo.sh cluster down`.

## Reference

### Create the cluster (optional)
`./demo.sh cluster` creates the demo deployment on Elastic Cloud Hosted with Terraform (provider `elastic/ec`, files in `terraform/`).

Prerequisites (one time):
1. Create an account at [cloud.elastic.co](https://cloud.elastic.co) (a free trial is enough).
2. In the Cloud console go to **Organization > API keys** (or your profile menu > *Organization* > *API keys*) and create a key with the **Deployment** role (Admin) on all deployments. Copy it: it is shown only once.
3. Put it in `config.env` as `EC_API_KEY`, and choose the deployment name with `CLUSTER_NAME`.
4. Install [Terraform](https://developer.hashicorp.com/terraform/install) 1.3 or later (`brew install terraform` on macOS).

Then:
```bash
./demo.sh cluster plan          # preview
./demo.sh cluster up            # deployment (ES + Kibana + Integrations Server), API key, updates config.env
./demo.sh cluster status        # Terraform endpoints (use the direct ones in config.env)
./demo.sh cluster down          # destroys the deployment (asks for confirmation)
```
- The name is `CLUSTER_NAME` in `config.env` (it overrides `deployment_name` in the tfvars). Region, hardware profile, version and sizes are in `terraform/terraform.tfvars`, copied from `terraform.tfvars.example` on the first run.
- `up` writes `ES_URL`, `KIBANA_URL`, `ES_API_KEY` and `OTLP_ENDPOINT` in `config.env` and tries to enable the Workflows UI.
- The API key is a single one (`ES_API_KEY`, with the privileges of the deployment's admin user) and is also used for OTLP. `up` tries to read the managed OTLP endpoint from the Elastic Cloud API: if it is not found it warns, and you copy `OTLP_ENDPOINT` from the Cloud console.
- `ES_URL` and `KIBANA_URL` are the direct endpoints shown in the Cloud console (`https://<alias>.es.<region>.<cloud>.cloud.es.io`).
- `NOTIFY_EMAIL_TO` stays manual: `up` only adds an empty line for it.

### Notifications: email
All the notifications are emails sent through the prebuilt Elastic Cloud SMTP connector (`Elastic-Cloud-SMTP`, ID `elastic-cloud-email`): the scripts create nothing, they only check that it exists. The recipient is `NOTIFY_EMAIL_TO` in `config.env`.

In the workflow YAMLs the email steps are plain `type: email` steps, with `to` and `subject` written in the step, so you can read and edit them as they are. At deploy time (`render_yaml` in `lib/es.sh`) three placeholders are replaced: `__SMTP_CONNECTOR__` (the connector ID), `__NOTIFY_EMAIL_TO__` (the recipient) and `__KIBANA_BASE__` (`KIBANA_URL`, plus `/s/<space>` when `KIBANA_SPACE` is set, so links open in the right space). To change the subject of an email, edit the `subject` of its step (Liquid allowed). Messages are plain text, with links written as `label: url`.

After changing `NOTIFY_EMAIL_TO` or any URL, run `setup` again: the workflows already in the cluster keep the old values.

| Demo | Message | Added content |
|---|---|---|
| Observability | diagnosis outcome | link to the alert (Observability > Alerts filtered on the ID) and to the case |
| Security | approval request and outcome (`wf-sec-aitool-isolate-approval`) | two `email` steps: before the approval, with the link to the execution where you click Isolate or Decline (`waitForApproval` has no email channel, only Slack), and after it, with the outcome: approved, declined or no decision (timeout) |
| Security | final report (`wf-sec-attack-confirm`) | the hunting agent summary (case and isolation status `pending_approval` or `not_requested`), links to Attack Discovery, alerts and the case (taken from the agent's structured output), and a "Human actions required" line (if an isolation is waiting, approve or decline it from the approval email or from Workflows > `wf-sec-aitool-isolate-approval` > Executions) |

### Objects created
Objects live in the default space (or `KIBANA_SPACE`). "When": the command that creates it (`setup`, `data`, `app up`...), `runtime` = created while you run the demo, `manual` = you do it in the UI.

#### Search (`./demo.sh search setup`)
| Object | Name / ID | Details | Label | When |
|---|---|---|---|---|
| Ingest pipeline | `wf-search-set-timestamp` | sets `@timestamp` at indexing time | `_meta.labels` | setup |
| Synonyms set | `wf-search-product-synonyms` | starts with the `seed` rule only (`tee, t-shirt`) | name | setup |
| Index | `wf-search-products` | 81 products from `search-app/products.json`, analyzer with updateable synonym_graph | `_meta.labels` | setup |
| Index | `wf-search-logs` | 7 simulated search logs; the app adds the searches from the search bar | `_meta.labels` | setup, reset, runtime |
| Workflow | `wf-search-zero-results-fix` | manual trigger; ES\|QL, `ai.prompt`, `waitForApproval`, notification | `tags` | setup |
| Synonym rules | one per proposed term | added after approval; `reset` removes them | name | runtime |
| Container app | `wf-search-app` (image `wf-search-app:latest`) | search bar on `http://localhost:APP_PORT`; reads and writes only `wf-search-*` objects | - | `app up` |

#### Observability (`./demo.sh o11y setup`)
| Object | Name / ID | Details | Label | When |
|---|---|---|---|---|
| Agent Builder agent | `wf-o11y-ms-sre` | SRE for the web store; ES\|QL tools and platform mapping | `labels` | setup |
| Workflow | `wf-o11y-ms-degradation-triage` | `alert` trigger; agent, `cases.createCase`, notification with links to the alert and the case | `tags` | setup |
| Alerting rule | `wf-o11y-ms-service-degradation` | `.es-query` ES\|QL, every 1m, errors > 5% with at least 20 requests; created enabled | `tags` | setup |
| "Run Workflow" action on the rule | to `wf-o11y-ms-degradation-triage`, one run per alert | set by the script when the rule is created; if Kibana refuses it, the script says so and you add it by hand | - | setup |
| Observability case | `[<service>] <rule>: microservice degradation` | severity high | `tags` | runtime |
| OpenTelemetry Demo app | `~/opentelemetry-demo` | clone + `otelcol-config-extras.yml` (contains the API key) + Docker containers | - | `app start` |
| flagd feature flags | `adFailure`, `adHighCpu`, ... | changed by `degrade <scenario>`, restored by `degrade off` | - | runtime |

#### Security (`./demo.sh security setup`)
| Object | Name / ID | Details | Label | When |
|---|---|---|---|---|
| Index | `wf-sec-threat-intel` | Local fake threat intelligence feed (no API key or network needed): 4 indicators with verdict, family and description. `203.0.113.42` (C2) and `beacon.exe` (implant), both malicious, match the attack from `./demo.sh security data`; `198.51.100.5` is suspicious and `192.0.2.10` benign. Queried by `wf-sec-esql-enrich-indicator`. To use a real feed, replace that tool with a workflow that makes an HTTP call | `_meta.labels` | setup |
| Agent Builder tool (ES\|QL) | `wf-sec-esql-enrich-indicator` | indicator lookup in the threat intel index | `tags` | setup |
| Workflow (tool) | `wf-sec-aitool-open-case` | opens a security case, severity high; returns `case_id` and `case_url` to the agent | `tags` | setup |
| Workflow (tool) | `wf-sec-aitool-isolate-host` | starts `wf-sec-aitool-isolate-approval` in the background (`workflow.executeAsync`) and returns `status: pending_approval` to the agent at once | `tags` | setup |
| Workflow (started by the tool above) | `wf-sec-aitool-isolate-approval` | approval email, `waitForApproval` (10 min), isolation (demo log only), outcome email | `tags` | setup |
| Workflow | `wf-sec-attack-confirm` | `manual` trigger (run from the attack); `wf-sec-hunter` agent with structured output (confirmed, summary, host, case_id, case_url, isolation_status), final email with links and a "Human actions required" line | `tags` | setup |
| Agent Builder tools (2) | `wf-sec-aitool-open-case` and `wf-sec-aitool-isolate-host` (same IDs as the two tool workflows) | `workflow` type | `tags` | setup |
| Agent Builder agent | `wf-sec-hunter` | uses the 3 tools above (1 ES\|QL + 2 workflow) and the platform ES\|QL tools | `labels` | setup |
| Synthetic alerts and events | index `.alerts-security.alerts-<space>` | ransomware chain on `app-staging-03` (user `dave`) | - | `data` |
| Attack Discovery run | the attack found in the alerts | started automatically by `security data` (or `security discover`) | - | `data` |
| "Run workflow" action on the attack | to `wf-sec-attack-confirm` | you run it from the attack in the UI | - | manual |
| Security case | title chosen by the agent | severity high | `tags` | runtime |

The platform LLM connector is never created: it is preconfigured and the scripts only use it.

### Naming and labels
Every object carries the prefix of its demo (`wf-search`, `wf-o11y`, `wf-sec`), which makes it easy to find and delete, and its label (`search`, `o11y`, `security`) in addition to the `wf-*` tag used by cleanup. Case and workflow tags: `wf-search`, `wf-o11y`, `wf-o11y-ms`, `wf-sec`.

| Object | Where the label lives |
|---|---|
| Workflow | `tags` in the YAML (`workflows/*.yaml`) |
| Alerting rule, case | `tags` |
| Agent (Agent Builder) | `labels` |
| Tool (Agent Builder) | `tags` |
| Indices and pipelines | `_meta.labels` (visible in the mapping / `GET <index>`) |
| Synonyms sets | no label available: recognize them by the name `wf-search-product-synonyms` |

## License
Released under the [Apache License 2.0](LICENSE). Copyright 2026 Maurizio Romani.

This is a personal project, not an official Elastic product and not supported by Elastic. Elastic, Elasticsearch, Kibana and related names are trademarks of Elasticsearch B.V.
