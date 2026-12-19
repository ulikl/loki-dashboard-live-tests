# Task: verify the Grafana dashboards of the grafana-community/loki Helm chart

You run inside a Docker cloud sandbox. Working dir: `/home/agent/workspace/sandbox`.

## Steps
1. If `kubectl get nodes` fails, run `bash setup.sh` (k3d cluster + kube-prometheus-stack + Loki).
   Options: `--mode Monolithic|SimpleScalable|Distributed`, `--chart-version X.Y.Z`
   (`bash setup.sh --help`). Multi-component modes use in-cluster SeaweedFS as object storage.
2. Start Grafana access in the background:
   `kubectl port-forward -n monitoring svc/kps-grafana 3000:80 >/tmp/pf.log 2>&1 &`
3. Wait ~5 minutes after install so Prometheus has scraped Loki and recording rules have run.
4. Run `bash check.sh <mode>`: pushes sample logs (Loki has no log shipper here; streams are derived
   from the dashboards' LogQL queries, see `push_sample_logs.py --dry-run`), then runs
   `check_dashboards.py`. Output: `/home/agent/workspace/push-<mode>.txt` and `results-<mode>.json`.
5. Statuses: OK = data; MISS = a referenced metric (or Loki stream label) does not exist even
   without filters (`missing_refs` in the JSON); EMPTY = all metrics exist but the label filters
   exclude them; ERROR = query or datasource error (datasource ref, resolved uid and the available
   datasource are in the message). For every MISS, EMPTY or ERROR query, find the cause. Typical causes:
   - component not deployed in the current mode (e.g. bloom, pattern-ingester panels; in
     Monolithic/SimpleScalable all targets run in shared pods, so per-container selectors may not match),
   - metric not exposed by this Loki version (check `kubectl exec` on the Loki pod: `wget -qO- localhost:3100/metrics`),
   - recording rule missing or label mismatch (`job`, `namespace`, `cluster`, `container` selectors),
   - LogQL panel still MISS/EMPTY after the push: see `SKIPPED` lines in the push output,
   - hardcoded datasource uid in the dashboard JSON (ERROR "Data source not found"),
   - metric dropped by relabeling. For every MISS metric, before concluding "not exposed", cross-check:
     - scrape relabeling: `metricRelabelings` / `relabelings` of all ServiceMonitors and PodMonitors
       (`kubectl get servicemonitor,podmonitor -A -o yaml`) and `additionalScrapeConfigs`;
     - remote-write relabeling: `spec.remoteWrite[].writeRelabelConfigs` of the Prometheus CR
       (`kubectl get prometheus -A -o yaml`). These only affect the remote store, not queries against
       this Prometheus; note them as a risk for users who query the remote store;
     - the effective config: `curl -s localhost:9090/api/v1/status/config` (port-forward
       `svc/kps-kube-prometheus-stack-prometheus 9090:9090`), and whether the target exposes the
       metric at all (scrape its `/metrics` directly).
     Report the dropping rule (resource, field, regex) in the cause,
   - `container_spec_*` (CPU quota/period, memory limit) MISS: kube-prometheus-stack drops these
     by default (kubelet cAdvisor `metricRelabelings`, regex `container_spec.*`). This test keeps the
     default on purpose, since most deployments do. Report it as a dashboard issue: the panels depend
     on metrics a default kube-prometheus-stack does not keep; suggested fix is
     `kube_pod_container_resource_limits{resource="cpu"|"memory"}` from kube-state-metrics,
   - variable resolution in the script (verify the query manually via the Prometheus API).
6. Write `/home/agent/workspace/report.md`: summary counts, a table per dashboard of
   problem panels with cause and suggested fix, and anything that looks like a chart bug.
   End it with a section **"Open questions / data needed"**: every cause you could not confirm
   from the cluster or the source code, with what you checked, what data would settle it
   (e.g. a changelog entry, a metric after a longer runtime, a setting to enable) and which
   panels depend on it. Mark such causes as *unconfirmed* in the tables too.

## Rules
- Do not modify the chart. Changes are allowed only in `values/` (re-run `setup.sh` with the same
  `--mode`/`--chart-version` after).
- Do not publish ports or change network policy.
- Grafana admin password is in `~/grafana-admin.txt`; never print it into the report.
- No web search and no fetching of web pages. Use the cluster and the source code only: clone
  `https://github.com/grafana/loki.git` (tag `v<appVersion>`, see `helm -n loki list`) and
  `https://github.com/grafana-community/helm-charts.git` with `git clone --depth 1`. If that is not
  enough, record it under "Open questions / data needed" instead of searching.
