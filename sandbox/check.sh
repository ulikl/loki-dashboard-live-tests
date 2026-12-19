#!/usr/bin/env bash
# Runs INSIDE the sbx sandbox: push sample logs to Loki, then check all Loki dashboards in Grafana.
# Usage: check.sh [MODE]   (MODE only names the output files; default: current)
# Output: /home/agent/workspace/push-<MODE>.txt, results-<MODE>.json; table on stdout.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WS=/home/agent/workspace
MODE="${1:-current}"
export PATH="$HOME/.local/bin:$PATH"

kubectl port-forward -n monitoring svc/kps-grafana 3000:80 >/tmp/pf-grafana.log 2>&1 &
pf_grafana=$!
kubectl port-forward -n loki svc/loki-gateway 3100:80 >/tmp/pf-loki.log 2>&1 &
pf_loki=$!
trap 'kill $pf_grafana $pf_loki 2>/dev/null' EXIT

for _ in $(seq 1 30); do
  curl -fs localhost:3000/api/health >/dev/null && curl -s -o /dev/null localhost:3100/ && break
  sleep 1
done

if ! python3 "$HERE/push_sample_logs.py" >"$WS/push-$MODE.txt" 2>&1; then
  cat "$WS/push-$MODE.txt"
  exit 1
fi
tail -1 "$WS/push-$MODE.txt"
sleep 10 # let the ingester make the pushed entries queryable

python3 "$HERE/check_dashboards.py" --json "$WS/results-$MODE.json"
