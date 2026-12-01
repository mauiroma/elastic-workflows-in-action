#!/usr/bin/env bash
# Elastic Workflows in Action: a single entry point for the three demos and the cluster.
#
# Usage: ./demo.sh <area> <command> [options]
#   cluster   create or destroy a dedicated Elastic Cloud cluster with Terraform
#   search    Search demo: a search with no results fixes itself
#   o11y      Observability demo: a degraded microservice, diagnosed by an agent
#   security  Security demo: from Attack Discovery to a confirmed attack
#   all       "all setup [--no-app]" or "all cleanup": runs search, o11y and security in turn
#
# Help for an area:  ./demo.sh <area>     (for example ./demo.sh o11y)
# Configuration:     config.env (copy config.env.example); see README.md
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

help_top() { awk 'NR>1 && /^#/{sub(/^# ?/,"");print;next} NR>1{exit}' "$ROOT/demo.sh"; }
help_area() { awk 'NR>1 && /^#/{sub(/^# ?/,"");print;next} NR>1{exit}' "$ROOT/lib/$1.sh"; }

area="${1:-}"; [ $# -gt 0 ] && shift
case "$area" in ""|-h|--help|help) help_top; exit 0 ;; esac
case "$area" in
  cluster|search|o11y|security|all) ;;
  *) printf 'Unknown area: %s\n\n' "$area" >&2; help_top >&2; exit 1 ;;
esac

# The help of an area needs neither config.env nor a cluster
if [ "$area" != all ]; then
  case "${1:-}" in ""|-h|--help|help) help_area "$area"; exit 0 ;; esac
else
  case "${1:-}" in setup|cleanup) ;; *) help_top; exit 0 ;; esac
fi

. "$ROOT/lib/common.sh"

run_area() { # area args...  (cluster does not need the Elasticsearch/Kibana helpers)
  local a="$1"; shift
  [ "$a" = cluster ] || . "$ROOT/lib/es.sh"
  . "$ROOT/lib/$a.sh"
  "${a}_main" "$@"
}

if [ "$area" = all ]; then
  sub="$1"; shift
  for a in search o11y security; do
    log "=== $a: $sub ==="
    args=("$@")
    if [ "$a" = security ]; then  # security has no app: --no-app does not apply
      args=(); for x in "$@"; do [ "$x" = --no-app ] || args+=("$x"); done
    fi
    ( run_area "$a" "$sub" ${args[@]+"${args[@]}"} )
  done
else
  run_area "$area" "$@"
fi
