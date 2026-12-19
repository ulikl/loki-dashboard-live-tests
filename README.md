# loki-dashboard-live-tests

## Loki chart dashboard sandbox

A Docker cloud sandbox (`sbx --cloud`) that deploys the
[grafana-community/loki](https://artifacthub.io/packages/helm/grafana-community/loki) Helm chart
with its Grafana dashboards, ServiceMonitor and recording rules, and checks every dashboard panel.
The `opencode` agent can analyse the results using a free OpenCode Zen model, so no API key is needed.

Stack inside the sandbox: k3d → kube-prometheus-stack (Prometheus Operator, Prometheus, Grafana
with dashboard sidecar) + loki chart (canary for traffic) in one of three deployment modes:

| Mode | Workloads | Storage |
|---|---|---|
| `Monolithic` (default) | single Loki pod | filesystem |
| `SimpleScalable` | read / write / backend, 1 replica each | SeaweedFS (S3) in cluster |
| `Distributed` | distributor, ingester, querier, query-frontend, query-scheduler, index-gateway, compactor, ruler, bloom-planner, bloom-builder, bloom-gateway — 1 replica each. Also enables the features the dashboards expect: PVCs, retention + delete requests, a ruler recording rule with remote write to Prometheus, resource requests/limits | SeaweedFS (S3) in cluster |

Gateway and caches always run with 1 replica.

| File | Purpose |
|---|---|
| `sandbox/run-standard-test.sh` | **standard test procedure**, run on the host |
| `sandbox/cloud.sbxenv.yaml` | sandbox definition: opencode agent, 4 vCPU / 8 GiB, egress rules, upload |
| `sandbox/setup.sh` | runs in the sandbox: helm/kubectl/k3d, cluster, charts (`--mode`, `--chart-version`) |
| `sandbox/values/` | `kps-values.yaml`, `loki-common.yaml` + `loki-<mode>.yaml`, `loki-s3.yaml` |
| `sandbox/manifests/seaweedfs.yaml` | S3 object storage for multi-component modes |
| `sandbox/check.sh` | runs in the sandbox: port-forwards, `push_sample_logs.py`, then `check_dashboards.py` |
| `sandbox/check_dashboards.py` | runs every panel query via the Grafana API: OK / MISS (metric or Loki label absent even unfiltered) / EMPTY (filtered out) / ERROR (incl. datasource ref + available datasource) |
| `sandbox/push_sample_logs.py` | pushes sample logs matching every dashboard LogQL query (labels + line/logfmt filters) to the Loki gateway |
| `sandbox/agent_usage.py` | host-side: agent model + token usage (diff of `opencode stats`) prepended to each report |
| `sandbox/AGENTS.md` | the agent's task |

Tool and kube-prometheus-stack versions are pinned at the top of `setup.sh` (env overrides).

### Prerequisites
`sbx` ≥ 0.45 signed in (`sbx login`) with the Docker Agentic Platform plan. Cloud compute is
billed per second while running.

### Standard test
```bash
./sandbox/run-standard-test.sh                                   # Monolithic, default chart version
./sandbox/run-standard-test.sh -m all -v 22.0.1                  # all three modes in sequence
./sandbox/run-standard-test.sh -m Distributed --agent            # + opencode analysis -> report.md
./sandbox/run-standard-test.sh --model opencode/<id>-free --agent
./sandbox/run-standard-test.sh --agent --include=reports         # also upload sandbox/reports/ (earlier agent reports)
```
Steps: create or reuse sandbox `loki-dashboards` (TTL 1h, stop on timeout) → upload `sandbox/` →
per mode: `setup.sh` → wait 5 min (`-w`) → `check.sh` (`push_sample_logs.py` + `check_dashboards.py`) → optional agent report → results
in `./results/<timestamp>/<mode>/` (`setup.log`, `push.txt`, `check.txt`, `results.json`, `report.md`; with `--agent`
the report is also saved as `sandbox/reports/report-<mode>-loki-<chart version>-<UTC time>.md`) → stop
the sandbox (`--keep` leaves it running, `--rm` deletes it). Exit code is non-zero if any step failed.

A full `-m all` run takes ~45 min; extend the TTL if needed: `sbx --cloud ttl +30m loki-dashboards`.

List free models: `curl -s https://opencode.ai/zen/v1/models | grep -o '"[^"]*-free"'`

### Manual use
```bash
sbx --cloud env create --ttl 1h --on-timeout stop --force ./sandbox/cloud.sbxenv.yaml
sbx --cloud exec loki-dashboards bash /home/agent/workspace/sandbox/setup.sh --mode SimpleScalable --chart-version 22.0.1
sbx --cloud attach loki-dashboards        # interactive opencode; detach: Ctrl-\
```

### Looking at Grafana yourself
Through SSH (stays private):
```bash
sbx --cloud setup ssh                                     # once
ssh -L 3000:localhost:3000 <sandbox-id>@sbx_cloud \
  'kubectl port-forward -n monitoring svc/kps-grafana 3000:80'
# http://localhost:3000  user admin, password:
sbx --cloud exec loki-dashboards cat /home/agent/grafana-admin.txt
```
`sbx --cloud port publish` would also work but gives a **public** URL; `port unpublish` afterwards.

### Cleanup
```bash
sbx --cloud ttl loki-dashboards            # time left
sbx --cloud stop loki-dashboards           # pause, no compute billed
sbx --cloud env rm --force ./sandbox/cloud.sbxenv.yaml   # delete for good
```
