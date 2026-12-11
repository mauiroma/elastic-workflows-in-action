# Security demo: attack data

Details of `./demo.sh security data`. The main flow of the demo is in the [README](../README.md#security).

## Usage

```bash
./demo.sh security data [--chains <name>[,<name>...]|all] [--noise-alerts N] [--no-prebuilt] [--keep-prebuilt] [--cleanup]
```

- `--chains`: which attack chains to load (default `ransomware`).
- `--noise-alerts N`: adds N unrelated background alerts (other hosts, real prebuilt rules, spread over the 12 hours), so the attacks have to be found among them.
- `--no-prebuilt`, `--keep-prebuilt`: see [Prebuilt rules](#prebuilt-rules).
- `--cleanup`: removes the data.

## Attack chains

Each chain is a group of related synthetic alerts on one host, linked to real Elastic prebuilt rules (severity and risk score are those of the rule, so chains have mixed severities; `critical` is all critical). Default: `ransomware`.

| Chain | Attack type | Host / user | Alerts | Severity |
|---|---|---|---|---|
| `ransomware` | ransomware | `app-staging-03` / dave | 6 | high 4, medium 2 |
| `exfil` | data exfiltration | `fin-db-01` / carol | 5 | medium 3, low 2 |
| `bruteforce` | SSH brute force and persistence | `web-02` / svc-deploy | 4 | low 2, high 1, medium 1 |
| `webshell` | web server compromise | `dmz-web-05` / www-data | 5 | high 3, medium 1, low 1 |
| `adattack` | Active Directory attack | `ws-eng-12` / frank | 4 | medium 2, high 1, low 1 |
| `critical` | credential theft, ESXi, malware, ransomware | `adm-ws-03` / svc-vcenter | 4 | critical 4 |
| `cloudbreach` | cloud breach | `k8s-node-03` / deploy | 5 | critical 1, high 2, medium 2 |
| `phishing` | phishing on a Windows laptop | `fin-laptop-12` / grace | 5 | high 1, medium 4 |
| `identity` | business email compromise (M365/Entra) | `entra-sync-01` / heidi | 5 | high 1, medium 3, low 1 |
| `pivot` | container abuse and pivot | `bastion-01` / ops | 5 | high 1, medium 3, low 1 |

`all` loads the 10 chains (48 alerts). Everything falls in the **last 12 hours**: each chain starts at a different time (from about 10.5 hours to 30 minutes ago), steps are seconds apart when a tool acts alone and minutes or hours apart when a human is involved, and each alert is written 60 seconds after its triggering event. Every host is an on-prem VMware VM with a full inventory (IPs, MAC, OS, `cloud.*` fields for the hypervisor), so the Kibana host panel shows real values. Times are computed when `data` runs: re-run it to move the scenario back to "now".

**Campaigns and lateral movement.** The chains are not all independent: some belong to the same actor and continue each other through a lateral movement step (an RDP or SSH session from the previous host, visible as the `source.ip` of the first alert of the next chain and as network and login events). Attacker addresses are in the threat intelligence index, internal addresses are those of the host inventory.

| Campaign | Attacker address | Path |
|---|---|---|
| A | `203.0.113.42` (C2) | `ransomware` on `app-staging-03` (10.0.0.50), then RDP to `adm-ws-03` (10.30.9.103): `critical` |
| B | `198.51.100.5` (scanner), `198.51.100.77` (exfiltration server) | `bruteforce` on `web-02` (10.20.2.12), then SSH to `fin-db-01` (10.20.1.11): `exfil` |
| C | `203.0.113.99` (exploitation, reverse shell, SSH tunnel) | `webshell` on `dmz-web-05` (172.16.10.25), then SSH to `bastion-01`: `pivot`, then SSH to `k8s-node-03` (10.20.6.43): `cloudbreach` |
| D | `203.0.113.150` (phishing payload server) | `phishing` on `fin-laptop-12` (10.30.5.212), then RDP to `ws-eng-12` (10.30.4.112): `adattack` |
| E | `198.51.100.200` (credential stuffing) | `identity` on `entra-sync-01`, standalone |

Attack Discovery can find one attack across several hosts for campaigns A to D, and a separate one for E. If your threat intel index predates `203.0.113.150` and `198.51.100.200`, run `./demo.sh security setup` again to add them.

## What each chain does

- `ransomware`: ransomware on `app-staging-03` (user `dave`).
- `exfil`: database dump, archive, rclone to `198.51.100.77`, 2.4 GB uploaded, evidence deleted (`fin-db-01`, `carol`).
- `bruteforce`: SSH brute force, then new sudo user and cron persistence (`web-02`).
- `webshell`: exploit from `203.0.113.99`, web shell, SUID privilege escalation, reverse shell (`dmz-web-05`).
- `adattack`: Kerberoasting, PsExec to the DC, DCSync, Domain Admins modified (`ws-eng-12`, `frank`).
- `critical`: Invoke-Mimikatz, ESXi set to accept unsigned packages, malware, ransomware; all alerts critical (`adm-ws-03`, `svc-vcenter`).
- `cloudbreach`: container escape, IMDS credentials, AdministratorAccess granted, CloudTrail stopped, backup vault deleted (`k8s-node-03`, `deploy`).
- `phishing`: mshta payload, scheduled task, UAC bypass, Defender exclusion, startup persistence (`fin-laptop-12`, `grace`).
- `identity`: brute force, impossible travel, MFA bypass, inbox forwarding rule, mailbox delegation (M365/Entra, `heidi`).
- `pivot`: docker socket, privileged container, reverse SSH tunnel, agent killed (`bastion-01`, `ops`).

## Prebuilt rules

The alerts are linked to **real Elastic prebuilt detection rules**: on the first run `data` installs the prebuilt rules (all disabled, they do not run) and each synthetic alert takes name, rule id, severity, risk score and MITRE data of the matching prebuilt rule, so the rule link in the alert opens a real rule. Alerts with no match keep a synthetic rule (the script lists them). Only the prebuilt rules linked to the alerts are kept (about 50, disabled); the others are removed, and enabled rules are never touched. `--keep-prebuilt` keeps all of them, `--no-prebuilt` skips the whole step. `cleanup` removes the alerts but leaves the kept rules installed.
