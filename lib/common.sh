#!/usr/bin/env bash
# Common functions: configuration, colors and log helpers. Sourced by demo.sh (never run directly).
set -euo pipefail

if [ -f "$ROOT/config.env" ]; then set -a; . "$ROOT/config.env"; set +a; fi
# Notifications go by email through the prebuilt SMTP connector (recipient: NOTIFY_EMAIL_TO in config.env).
SMTP_CONNECTOR_ID="${SMTP_CONNECTOR_ID:-elastic-cloud-email}"; SMTP_CONNECTOR_NAME="${SMTP_CONNECTOR_NAME:-Elastic-Cloud-SMTP}"

# Labels applied to every created object (tag/labels/_meta depending on the object)
LABEL_SEARCH="search"; LABEL_O11Y="o11y"; LABEL_SEC="security"

c_red=$'\033[31m'; c_grn=$'\033[32m'; c_yel=$'\033[33m'; c_off=$'\033[0m'
log()  { printf '%s\n' "${c_grn}==>${c_off} $*"; }
warn() { printf '%s\n' "${c_yel}[!]${c_off} $*" >&2; }
die()  { printf '%s\n' "${c_red}[x]${c_off} $*" >&2; exit 1; }
todo() { printf '%s\n' "${c_yel}[MANUAL]${c_off} $*"; }

for b in curl jq awk sed; do command -v "$b" >/dev/null 2>&1 || die "'$b' must be installed"; done
