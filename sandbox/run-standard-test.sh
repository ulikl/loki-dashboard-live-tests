#!/usr/bin/env bash
# Standard test procedure for the Loki chart dashboards, run from the HOST.
#   1. create (or reuse) the cloud sandbox from cloud.sbxenv.yaml (TTL 1h, stop on timeout)
#   2. upload the current sandbox/ files
#   3. per deployment mode: setup.sh -> wait for scrapes/rules -> check.sh (push sample logs + check)
#   4. optional: opencode analysis of empty panels (report.md)
#   5. copy results to ./results/<timestamp>/<mode>/, agent reports also to
#      sandbox/reports/report-<mode>-loki-<chart version>-<UTC time>.md, and stop the sandbox
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="$HERE/cloud.sbxenv.yaml"
NAME="$(sed -n 's/^name: *//p' "$ENV_FILE")"
WS=/home/agent/workspace
REMOTE=$WS/sandbox

MODES="Monolithic"
CHART_VERSION=""
CHART=""
MODEL=""
WAIT_MIN=5
TTL=1h
AGENT=0
END_ACTION=stop
OPTIONAL_DIRS=(reports)   # not uploaded unless named with --include
INCLUDE=()
OUT="$PWD/results/$(date +%Y%m%d-%H%M%S)"

usage() {
  cat <<EOF
Usage: run-standard-test.sh [options]
  -m, --modes LIST           comma-separated: Monolithic,SimpleScalable,Distributed or 'all' (default: Monolithic)
  -v, --chart-version VER    loki chart version (default: setup.sh default)
  -c, --chart PATH           test a local loki chart (dir is packaged with 'helm package', or a .tgz)
      --model ID             free OpenCode Zen model, e.g. opencode/deepseek-v4.1-flash-free
  -w, --wait MIN             minutes to wait after deploy before checking (default: $WAIT_MIN)
      --ttl DUR              sandbox TTL when created (default: $TTL)
  -a, --agent                let opencode analyse empty/error panels and write report.md
      --keep                 leave the sandbox running at the end (default: stop it)
      --rm                   delete the sandbox at the end
  -o, --out DIR              results directory (default: ./results/<timestamp>)
      --include LIST         also upload these optional dirs (comma-separated): ${OPTIONAL_DIRS[*]}
                             e.g. --include=reports to let the agent see earlier reports
EOF
}

while (($#)); do
  case "$1" in
    -m | --modes) MODES="${2:?}"; shift 2 ;;
    -v | --chart-version) CHART_VERSION="${2:?}"; shift 2 ;;
    -c | --chart) CHART="${2:?}"; shift 2 ;;
    --model) MODEL="${2:?}"; shift 2 ;;
    -w | --wait) WAIT_MIN="${2:?}"; shift 2 ;;
    --ttl) TTL="${2:?}"; shift 2 ;;
    -a | --agent) AGENT=1; shift ;;
    --keep) END_ACTION=keep; shift ;;
    --rm) END_ACTION=rm; shift ;;
    -o | --out) OUT="${2:?}"; shift 2 ;;
    --include) IFS=, read -ra INCLUDE <<<"${2:?}"; shift 2 ;;
    --include=*) IFS=, read -ra INCLUDE <<<"${1#--include=}"; shift ;;
    -h | --help) usage; exit 0 ;;
    *) echo "unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
done
[[ "$MODES" == all ]] && MODES="Monolithic,SimpleScalable,Distributed"
IFS=, read -ra MODE_LIST <<<"$MODES"
for d in "${INCLUDE[@]}"; do
  [[ " ${OPTIONAL_DIRS[*]} " == *" $d "* ]] || { echo "unknown --include '$d' (valid: ${OPTIONAL_DIRS[*]})" >&2; exit 2; }
done

log() { printf '\n[%s] ==> %s\n' "$(date +%H:%M:%S)" "$*"; }
sx() { sbx --cloud --no-input exec "$NAME" "$@"; }

env_args=()
[[ -n "$MODEL" ]] && env_args+=(--env-arg "model=$MODEL")

if sbx --cloud inspect "$NAME" >/dev/null 2>&1; then
  log "Reusing sandbox $NAME"
  # exec refuses a sandbox that is still stopping; it auto-starts a stopped one
  while sbx --cloud inspect "$NAME" --format json | grep -q '"state": *"stopping"'; do sleep 5; done
else
  log "Creating sandbox $NAME (TTL $TTL, stop on timeout)"
  sbx --cloud --no-input env create --ttl "$TTL" --on-timeout stop --force "${env_args[@]}" "$ENV_FILE"
fi
if ((AGENT)) && [[ -z "$MODEL" ]]; then MODEL="$(sx printenv OPENCODE_MODEL || true)"; fi

log "Uploading sandbox files"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
excludes=(--exclude=./results)
for d in "${OPTIONAL_DIRS[@]}"; do
  [[ " ${INCLUDE[*]} " == *" $d "* ]] || excludes+=(--exclude="./$d")
done
tar -czf "$tmp/sandbox.tgz" -C "$HERE" "${excludes[@]}" .
sbx --cloud cp "$tmp/sandbox.tgz" "$NAME:$WS/sandbox.tgz"
sx bash -c "mkdir -p $REMOTE && tar -xzf $WS/sandbox.tgz -C $REMOTE && rm $WS/sandbox.tgz"
if [[ -n "$CHART" ]]; then
  [[ -n "$CHART_VERSION" ]] && { echo "--chart and --chart-version are mutually exclusive" >&2; exit 2; }
  if [[ -d "$CHART" ]]; then
    log "Packaging local chart $CHART"
    helm package "$CHART" -d "$tmp" >/dev/null
    chart_tgz="$(ls "$tmp"/*.tgz | grep -v sandbox.tgz)"
  else
    chart_tgz="$CHART"
  fi
  log "Uploading $(basename "$chart_tgz") ($(du -h "$chart_tgz" | cut -f1))"
  sbx --cloud cp "$chart_tgz" "$NAME:$WS/loki-chart.tgz"
fi

failed=0
for mode in "${MODE_LIST[@]}"; do
  dir="$OUT/$mode"
  mkdir -p "$dir"
  setup_args=(--mode "$mode")
  [[ -n "$CHART_VERSION" ]] && setup_args+=(--chart-version "$CHART_VERSION")
  [[ -n "$CHART" ]] && setup_args+=(--chart "$WS/loki-chart.tgz")

  log "[$mode] Deploying"
  if ! sx bash "$REMOTE/setup.sh" "${setup_args[@]}" 2>&1 | tee "$dir/setup.log"; then
    echo "setup failed for $mode, see $dir/setup.log" >&2
    failed=1
    continue
  fi

  log "[$mode] Waiting $WAIT_MIN min for scrapes and recording rules"
  sleep $((WAIT_MIN * 60))

  log "[$mode] Pushing sample logs and checking dashboards"
  sx bash "$REMOTE/check.sh" "$mode" 2>&1 | tee "$dir/check.txt" || failed=1
  sbx --cloud cp "$NAME:$WS/push-$mode.txt" "$dir/push.txt" || true
  sbx --cloud cp "$NAME:$WS/results-$mode.json" "$dir/results.json" || true

  if ((AGENT)); then
    log "[$mode] opencode analysis ($MODEL)"
    sx rm -f "$WS/report.md"   # never pick up the previous mode's report
    sx bash -c "cd $REMOTE && opencode stats --all --models --cost --project ." >"$dir/stats-before.txt" 2>&1 || true
    sx bash -c "cd $REMOTE && opencode run ${MODEL:+-m $MODEL} \
      'Follow AGENTS.md. Loki is deployed in $mode mode; results are in $WS/results-$mode.json. Skip steps 1, 3 and 4.'" \
      2>&1 | tee "$dir/agent.log" || failed=1
    sx bash -c "cd $REMOTE && opencode stats --all --models --cost --project ." >"$dir/stats-after.txt" 2>&1 || true
    if sbx --cloud cp "$NAME:$WS/report.md" "$dir/report.md"; then
      # prepend agent model + token usage to the report
      { python3 -I "$HERE/agent_usage.py" "$dir/stats-before.txt" "$dir/stats-after.txt" "${MODEL:-default}"
        cat "$dir/report.md"; } >"$dir/report.tmp" && mv "$dir/report.tmp" "$dir/report.md"
      version="${CHART_VERSION:-$(sed -n 's/.*Installing grafana-community\/loki \([^ ]*\) .*/\1/p' "$dir/setup.log" | tail -1)}"
      mkdir -p "$HERE/reports"
      report="$HERE/reports/report-$mode-loki-${version:-unknown}-$(date -u +%Y%m%dT%H%MZ).md"
      cp "$dir/report.md" "$report"
      log "[$mode] report saved: $report"
    else
      echo "no report.md written by the agent for $mode" >&2
      failed=1
    fi
  fi
done

log "Results in $OUT"
for mode in "${MODE_LIST[@]}"; do
  printf '  %-15s %s\n' "$mode" "$(grep -h -E '^[0-9]+ dashboards' "$OUT/$mode/check.txt" 2>/dev/null || echo 'no result')"
done

case "$END_ACTION" in
  stop) log "Stopping $NAME (no compute billed while stopped)"; sbx --cloud stop "$NAME" ;;
  rm) log "Deleting $NAME"; sbx --cloud --no-input env rm --force "$ENV_FILE" ;;
  keep) log "Leaving $NAME running"; sbx --cloud ttl "$NAME" || true ;;
esac
exit "$failed"
