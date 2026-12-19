## Agent run

| model | tokens (approx.) | steps | cost |
|---|---:|---:|---:|
| `opencode/deepseek-v4.1-flash-free` | not recorded per run | - | $0.00 |

Per-run usage was not captured for this report. All agent runs of 2026-12-12 together
(Monolithic, SimpleScalable, aborted Distributed) used about 21.5m tokens in 240 steps (`opencode stats`).

# Grafana dashboard verification — `grafana-community/loki` 22.0.1 (SimpleScalable)

## Environment under test

| Item | Value |
|---|---|
| Chart | `loki-22.0.1` (Helm release `loki`, namespace `loki`) |
| Loki version | `3.7.11` (revision `56f8c86a`, branch `release-3.7.x`) |
| Deployment mode | **SimpleScalable** — `backend` 1 replica, `read` 1 replica, `write` 1 replica (`singleBinary.replicas=0`) |
| Running pods | `loki-backend-0` (containers `backend`, `loki-sc-rules`), `loki-read-*` (`read`), `loki-write-0` (`write`), `loki-gateway`, `loki-canary`, 2 memcached pods |
| Storage | S3 via in-cluster SeaweedFS (`http://seaweedfs.loki-storage.svc.cluster.local:8333`), bucket `loki-chunks`, schema `v13` + **TSDB** |
| Bloom | `bloom_build.enabled=false`, `bloom_gateway.enabled=false` |
| Pattern ingester | `pattern_ingester.enabled=false` |
| Compactor | No `compactor:` block in the rendered config → retention disabled, delete-request store not configured |
| Ruler | S3 rule storage, local WAL dir `/var/loki/ruler-wal`, **no rule groups**, `ruler.remote_write` not enabled |
| Object-store instrumentation | `storage_config.use_thanos_objstore=false` (S3 client metrics only) |
| Prometheus | kube-prometheus-stack, **no** `additionalScrapeConfigs`, **no** `remoteWrite` (so no remote-write relabel risk here) |
| Loki ServiceMonitor | `relabelings`: `job = loki/$1` (result `loki/loki-read|write|backend`) and `app_instance=loki`; **no** `metricRelabelings` |
| Grafana | `13.4.0` |
| Datasources | Prometheus `uid=prometheus`, Loki `uid=loki` |
| Results file | `/home/agent/workspace/results-SimpleScalable.json` |
| Sample logs | 20 LogQL queries, 7 streams × 40 entries pushed (`push-SimpleScalable.txt`, HTTP 204) |

**Target layout in SimpleScalable** (from `pkg/loki/loki.go`): `Read={QueryFrontend,Querier}`, `Write={Ingester,Distributor,PatternIngester}`, `Backend={QueryScheduler,Ruler,Compactor,IndexGateway,BloomPlanner,BloomBuilder,BloomGateway}`. All targets of a group share one pod, one container name (`read`/`write`/`backend`) and one `job` (`loki/loki-read` / `loki/loki-write` / `loki/loki-backend`). This is the root of most findings below.

> Caveat on LogQL: all 20 LogQL targets are marked OK because `push_sample_logs.py` synthesises one stream per dashboard query (including streams for `job="loki/bloom-planner"`, which does not exist). The 9 OK Bloom LogQL panels are therefore **test-data artefacts**, not evidence that Bloom is running. 141 of the 161 OK targets are Prometheus panels.

---

## Summary

**13 dashboards, 545 panel queries: 161 OK, 232 MISS, 148 EMPTY, 4 ERROR.**

| Dashboard | OK | MISS | EMPTY | ERROR | Total |
|---|---:|---:|---:|---:|---:|
| Loki / Bloom Build | 5 | 58 | 44 | 0 | 107 |
| Loki / Bloom Gateway | 4 | 47 | 31 | 4 | 86 |
| Loki / Chunks | 24 | 0 | 0 | 0 | 24 |
| Loki / Deletion | 5 | 6 | 1 | 0 | 12 |
| Loki / Logs | 4 | 1 | 5 | 0 | 10 |
| Loki / Object Store Thanos | 0 | 21 | 0 | 0 | 21 |
| Loki / Operational | 50 | 46 | 9 | 0 | 105 |
| Loki / Reads | 35 | 5 | 0 | 0 | 40 |
| Loki / Reads Resources | 2 | 15 | 42 | 0 | 59 |
| Loki / Recording Rules | 0 | 7 | 0 | 0 | 7 |
| Loki / Retention | 8 | 17 | 4 | 0 | 29 |
| Loki / Writes | 22 | 5 | 0 | 0 | 27 |
| Loki / Writes Resources | 2 | 4 | 12 | 0 | 18 |
| **Total** | **161** | **232** | **148** | **4** | **545** |

### Primary cause of every non-OK query

Each non-OK target is assigned one primary cause. Some panels have a secondary cause (noted per dashboard).

| Cause | MISS | EMPTY | ERROR | Total | Meaning |
|---|---:|---:|---:|---:|---|
| **BLOOM** | 75 | 26 | 0 | **101** | Bloom planner/builder/gateway not deployed (`bloom_build.enabled=false`, `bloom_gateway.enabled=false`). Includes `loki_bloom*` metrics and panels whose `job`/`container` selector names a Bloom component. |
| **BACKEND** | 63 | 0 | 0 | **63** | Only the configured object-store backend emits client metrics. This deployment uses S3; GCS/Azure/Bigtable/Dynamo/Consul clients are not configured. |
| **APPINST** | 0 | 111 | 0 | **111** | Dashboards filter cAdvisor/kubelet/kube-state/node-exporter series on `app_instance`, which only the chart's own ServiceMonitor adds. 83 of the 111 also select a component container name that does not exist in SimpleScalable. |
| **CADSPEC** | 26 | 0 | 0 | **26** | `container_spec_cpu_quota` / `container_spec_cpu_period` / `container_spec_memory_limit_bytes` are dropped by kube-prometheus-stack's kubelet ServiceMonitor (`metricRelabelings: action: drop, regex: container_spec.*`). |
| **OBJSTORE** | 21 | 0 | 0 | **21** | `loki_objstore_bucket_*` is only registered when `storage_config.use_thanos_objstore: true`; this deployment uses `false`. |
| **BOLTDB** | 14 | 0 | 0 | **14** | `loki_boltdb_shipper_request_duration_seconds_*` is registered by the BoltDB-shipper index client; the schema uses TSDB, so only `loki_tsdb_shipper_*` is emitted. |
| **RETENTION** | 14 | 0 | 0 | **14** | Compactor retention is disabled, so `loki_boltdb_shipper_retention_*` marker/sweeper metrics have no series. |
| **RULERWAL** | 8 | 0 | 0 | **8** | `ruler.remote_write` is disabled: `newWALRegistry()` returns a null registry, so no `loki_ruler_wal_*` metrics. Plus `loki_prometheus_rule_group_rules` (no rule groups loaded). |
| **DELETION** | 7 | 0 | 0 | **7** | Delete-request store not configured, so deletion metrics (`loki_compactor_delete_requests_*`, `loki_compactor_deleted_lines`, `loki_compactor_apply_retention_operation_total`) are not registered. |
| **JOB** | 0 | 6 | 0 | **6** | Query filters `job=~"...-query-frontend"` / `-query-scheduler` / `-querier` / `-ruler` / `-distributor` / `loki/index-gateway`, but the actual jobs are `loki/loki-read|write|backend`. |
| **CONTAINER** | 0 | 3 | 0 | **3** | Query filters `container=~".*distributor.*"` / `.*ingester.*` / `.*querier.*`; the SimpleScalable container names are `write` / `read`. |
| **LAZY_REMOVED** | 3 | 0 | 0 | **3** | `loki_discarded_samples_total` is a lazy CounterVec (no discarded samples yet); `loki_distributor_ingester_append_failures_total` was removed upstream. |
| **ZERO** | 0 | 2 | 0 | **2** | Query has data but the value is 0 and the panel filters it (`> 0`, ratio) — no streams created / no chunks flushed in the rate window. |
| **DSUID** | 0 | 0 | 4 | **4** | Four targets hard-code datasource UID `000000134`. |
| **PROMTAIL** | 1 | 0 | 0 | **1** | `promtail_custom_bad_words_total`; Promtail is not part of this chart. |
| **Total** | **232** | **148** | **4** | **384** | |

### Relabeling / metric-drop cross-check

Before attributing a MISS to “metric not exposed”, the following were checked:

- **Loki ServiceMonitor** (`servicemonitor/loki`): only `relabelings` (job prefix + `app_instance`); **no `metricRelabelings`**. No `PodMonitor` exists in the `loki` namespace.
- **Prometheus CR** (`monitoring/kps-kube-prometheus-stack-prometheus`): `additionalScrapeConfigs: null`, `remoteWrite: null` (so no `writeRelabelConfigs`).
- **Effective Prometheus config** (`/api/v1/status/config`): the only drop rule that removes a MISS metric family is the kubelet cAdvisor `regex: container_spec.*`; the other drop rules cover cAdvisor/APIServer series that the dashboards do not query.
- **Target `/metrics` check**: every other MISS metric is either not registered in this configuration (Bloom, Thanos objstore, deletion/retention, ruler WAL, non-S3 object stores) or not emitted by the code path in use (`loki_boltdb_shipper_request_duration_seconds_*` under TSDB). None of the 109 distinct `missing_refs` names exists in Prometheus (0 present / 109 absent), so no MISS is caused by a filter excluding an existing series.

---

## Per-dashboard findings

### Loki / Bloom Build — 5 OK, 58 MISS, 44 EMPTY

| Problem panels | Queries | Cause | Suggested fix |
|---|---:|---|---|
| Overview/Tasks/Bloom building/Metas/Blocks/Retention: `Overall progress`, `Progress by tenant`, `Tasks`, `Tasks per builder`, `Series per task`, `Number of bytes from chunks…`, `Tasks per tenant`, `Tokens rate`, `tokens/s by collision type`, `Bloom size`, `Chunks indexed`, `Created/Deleted Metas`, `Created/Deleted Blocks`, `Blocks reused`, `Running now?`, `Retention running`, `Retention time`, plus planner/builder object-store `QPS`/`Latency` rows and `Required CPUs to not lag behind` | 46 (38 MISS, 8 EMPTY) | **BLOOM** | Enable `bloom_build.enabled=true` with planner/builder addresses, or do not install this dashboard while Bloom is disabled. Note that in SimpleScalable Bloom runs in the **backend** pod, so even with Bloom enabled the `job="loki/bloom-planner|bloom-builder"` selectors would not match (see chart bug 1). |
| Object Store planner/builder rows for GCS/Azure (`QPS Planner`, `Latency Planner`, `QPS Builder`, `Latency Builder`) | 16 MISS | **BACKEND** | Only the configured backend emits these metrics (S3 here). Hide unused backend rows or configure that object store. |
| Resource panels: `CPU`, `CPU per pod`, `Memory (workingset)`, `Memory per pod (workingset)`, `Container restarts`, `Container restarts reason per pod` | 36 EMPTY | **APPINST** (secondary: container) | cAdvisor/KSM series have no `app_instance`, and `container="bloom-builder"` does not exist. Add `app_instance` relabeling to the kubelet/KSM ServiceMonitors (or use `namespace`), and select the actual container. |
| `Memory (workingset)` / `Memory per pod (workingset)` limit refs | 4 MISS | **CADSPEC** | Replace `container_spec_memory_limit_bytes` with `kube_pod_container_resource_limits{resource="memory"}` (configure a memory limit first). |

Notes:
- `Required CPUs to not lag behind` additionally needs `loki_cell:bytes:rate1m`, a recording rule **not shipped by the chart** (see chart bug 7).
- Planner `Memory (workingset)` targets D/E still use `container=~"bloom-builder"` instead of `bloom-planner` (upstream copy/paste bug).

### Loki / Bloom Gateway — 4 OK, 47 MISS, 31 EMPTY, 4 ERROR

| Problem panels | Queries | Cause | Suggested fix |
|---|---:|---|---|
| All Bloom Gateway KPI/resource panels: filter ratios, `Bloom Store`, queue size/latency, processing time, block query latency, dequeue/tasks, cache size/rate/hit-miss, GC, readiness, restarts, CPU/memory/disk | 54 (37 MISS, 17 EMPTY) | **BLOOM** | Enable `bloom_gateway.enabled=true` or hide the dashboard. As above, the `job`/`container="bloom-gateway"` selectors also need to be adapted to SimpleScalable (backend pod). |
| Object Store GCS/Azure rows (`QPS`, `Latency`) | 8 MISS | **BACKEND** | Same as Bloom Build object-store rows. |
| Bloom Recorder: `Found/Skipped/Missing chunks`, `Filtered chunks`, `Found/Skipped/Missing series`, `Filtered series` | 4 ERROR | **DSUID** | Four targets hard-code `"uid": "000000134"`. Replace with `${datasource}` (chart bug 4). |
| `Memory (workingset)`, `Memory (heap inuse)` limit refs | 2 MISS | **CADSPEC** | Replace `container_spec_memory_limit_bytes` with KSM limits. |
| `Filter ratio - Index Gateway by route` | 1 EMPTY | **JOB** | Selects `job="loki/index-gateway"`; the index gateway runs in the backend pod with `job="loki/loki-backend"`. Use `job=~"(loki)/(.*index-gateway.*|.*-backend)"`. |

### Loki / Chunks — 24 OK

No problem panels. All queries use mode-tolerant regexes that match the SimpleScalable jobs.

### Loki / Deletion — 5 OK, 6 MISS, 1 EMPTY

| Problem panels | Queries | Cause | Suggested fix |
|---|---:|---|---|
| `Number of Pending Requests`, `Oldest Pending Request Age`, `Delete Requests Received / Day`, `Delete Requests Processed / Day`, `Failures in Loading Delete Requests / Hour`, `Lines Deleted / Sec` | 6 MISS | **DELETION** | Configure the compactor delete-request store and enable deletion/retention, or hide the deletion dashboard. |
| `Compactor CPU usage` | 1 EMPTY | **APPINST** | Uses the KSM recording rule `node_namespace_pod_container:container_cpu_usage_seconds_total:sum_irate`, which has no `app_instance`, and a `pod=~"(.*compactor.*|.*-backend.*|loki)"` regex. Add `app_instance` relabeling or drop it and match `loki-backend.*`. |

Note: `# of Delete Requests (received - processed)` is reported **OK** only because both sides are wrapped in `or on() vector(0)`; both underlying delete-request metrics are absent. Treat that OK as a false positive (chart bug 9).

### Loki / Logs — 4 OK, 1 MISS, 5 EMPTY

| Problem panels | Queries | Cause | Suggested fix |
|---|---:|---|---|
| `cpu`, `working set`, `tx`, `rx`, `restarts` | 5 EMPTY | **APPINST** | cAdvisor/KSM series have no `app_instance`; the `container` variable is also derived from `kube_pod_container_info{app_instance=…}` and resolves to nothing. Add the label to those scrapers or select on `namespace`. |
| `bad words` | 1 MISS | **PROMTAIL** | Requires `promtail_custom_bad_words_total`; Promtail is not deployed by this chart. Remove the panel or deploy a shipper that exposes it. |

`Log Rate` and `Logs` are OK with the pushed sample streams.

### Loki / Object Store Thanos — 0 OK, 21 MISS

| Problem panels | Queries | Cause | Suggested fix |
|---|---:|---|---|
| `RPS / operation`, `Error rate / operation`, `Transport error rate / method and status code`, `Op: Get/GetRange/Exists/Attributes/Upload/Delete` | 21 MISS | **OBJSTORE** | Only produced with `storage_config.use_thanos_objstore: true`. Enable Thanos objstore with a supported bucket, or hide the dashboard. (`loki_objstore_bucket_last_successful_upload_time` is present but the operation histograms are not.) |

### Loki / Operational — 50 OK, 46 MISS, 9 EMPTY

| Problem panels | Queries | Cause | Suggested fix |
|---|---:|---|---|
| Backend rows for Consul, Bigtable, Dynamo, GCS, Azure: `Latency By Operation`, `Status By Method`, `MutateRows/ReadRows/GetTable/ListTables Latency`, `Query Pages`, `Status By Operation`, Dynamo failure/consumed/throttled/dropped rates | 39 MISS | **BACKEND** | Not-configured backends do not emit client metrics. Hide unused rows or configure the matching backend. |
| BoltDB Shipper row: `Latency By Operation`, `Status By Method` | 4 MISS | **BOLTDB** | TSDB schema, so `loki_boltdb_shipper_request_duration_seconds_*` is not emitted. Remove the BoltDB row or point it at `loki_tsdb_shipper_*` / index-gateway metrics. |
| Distributor/Ingester/Querier `CPU Usage` + `Container Restarts` | 4 EMPTY | **APPINST** | No `app_instance` on cAdvisor/KSM series; the `container=~".*distributor.*"` / `.*ingester.*` / `.*querier.*` selectors also never match. |
| Distributor/Ingester/Querier `Memory Usage` | 3 EMPTY | **CONTAINER** | `go_memstats_heap_inuse_bytes` has `app_instance`, but `container=~".*distributor.*"` etc. do not match `write`/`read`. Use `container=~"write"` for distributor/ingester and `read` for querier. |
| `Discarded Lines`, `Discarded Lines Per Interval`, `Append Failures By Ingester` | 3 MISS | **LAZY_REMOVED** | `loki_discarded_samples_total` is a lazy CounterVec (no rejected samples yet). `loki_distributor_ingester_append_failures_total` was removed upstream — use `loki_distributor_ingester_append_timeouts_total` (chart bug 5). |
| `Streams Created/Sec`, `Chunks Flushed/Sec` | 2 EMPTY | **ZERO** | Metrics exist but the rate/increase is 0 in the window and the panel filters `> 0` / computes a ratio. Generate traffic or widen the range; not a bug. |

### Loki / Reads — 35 OK, 5 MISS

| Problem panels | Queries | Cause | Suggested fix |
|---|---:|---|---|
| BoltDB Index row: `QPS`, `Latency` (3 refs), `Per Pod Latency (p99)` | 5 MISS | **BOLTDB** | TSDB schema. Remove the BoltDB row or use the TSDB index metrics. |

Note: the `Bloom Gateway` row shows data because its job regex includes `|loki` and matches real read traffic; it is not Bloom Gateway data.

### Loki / Reads Resources — 2 OK, 15 MISS, 42 EMPTY

| Problem panels | Queries | Cause | Suggested fix |
|---|---:|---|---|
| `CPU`, `Memory (workingset)`, `Disk Reads`, `Disk Writes`, `Disk Space Utilization` for all component rows (query-frontend, query-scheduler, querier, index-gateway, ingester, bloom-gateway, ruler) | 37 EMPTY | **APPINST** (secondary: container/job) | No `app_instance` on cAdvisor/KSM/node-exporter, and the component container names do not exist in SimpleScalable (`read`/`write`/`backend`). Add the relabel and map components to the group container. |
| `CPU`, `Memory (workingset)` limit refs | 14 MISS | **CADSPEC** | Replace `container_spec_cpu_quota`/`container_spec_cpu_period`/`container_spec_memory_limit_bytes` with `kube_pod_container_resource_limits` (and configure resources). |
| `Memory (go heap inuse)` for query-frontend, query-scheduler, querier, ruler | 4 EMPTY | **JOB** | `job=~"(loki)/.*-query-frontend"` etc. do not match `loki/loki-read` / `loki/loki-backend`. Add `|.*-read` / `|.*-backend` alternatives. |
| `Memory (go heap inuse)` for bloom-gateway | 1 EMPTY | **BLOOM** | Bloom not deployed. |
| `Rules` (ruler) | 1 MISS | **RULERWAL** | `loki_prometheus_rule_group_rules` / `cortex_prometheus_rule_group_rules` require loaded rule groups; the ruler storage is empty. Load rules or remove the panel. |

### Loki / Recording Rules — 0 OK, 7 MISS

| Problem panels | Queries | Cause | Suggested fix |
|---|---:|---|---|
| `Appenders Not Ready`, `Samples Appended to WAL per Second`, `Series Created per Second`, `Write Behind`, `Samples Sent per Second`, `WAL Disk Size`, `Pending Samples` | 7 MISS | **RULERWAL** | `ruler.remote_write` is disabled, so `newWALRegistry()` returns `nullRegistry{}` and no `loki_ruler_wal_*` metric is registered. Enable ruler remote write or hide the dashboard. |

### Loki / Retention — 8 OK, 17 MISS, 4 EMPTY

| Problem panels | Queries | Cause | Suggested fix |
|---|---:|---|---|
| Retention/Marker/Sweeper panels: `Processed Tables Per Action`, `Modified Tables`, `Marks Creation Rate Per Table`, `Marked Chunks (24h)`, `Mark Table Latency` (3), `Delete Chunks (24h)`, `Delete Latency` (3), `Sweeper Lag`, `Marks Files to Process`, `Delete Rate Per Status` | 14 MISS | **RETENTION** | Retention is disabled (no `compactor:` block). Enable `compactor.retention_enabled` + `limits_config.retention_period`, or hide the retention sections. |
| `Mark Operations Per Status` | 1 MISS | **DELETION** | `loki_compactor_apply_retention_operation_total` only has series when retention actually expires chunks. |
| `CPU`, `Memory (workingset)` limit refs | 2 MISS | **CADSPEC** | Replace `container_spec_*` with KSM limits. |
| `CPU`, `Memory (workingset)` cAdvisor/KSM refs | 4 EMPTY | **APPINST** | Same `app_instance` + container selector issue. |

### Loki / Writes — 22 OK, 5 MISS

| Problem panels | Queries | Cause | Suggested fix |
|---|---:|---|---|
| BoltDB Index row: `QPS`, `Latency` (3 refs), `Per Pod Latency (p99)` | 5 MISS | **BOLTDB** | TSDB schema; hide the row or migrate to TSDB index metrics. |

The TSDB `Index` row is OK in SimpleScalable (unlike Monolithic), because the write path emits the TSDB operations it filters on.

### Loki / Writes Resources — 2 OK, 4 MISS, 12 EMPTY

| Problem panels | Queries | Cause | Suggested fix |
|---|---:|---|---|
| `CPU`, `Memory (workingset)`, `Disk Reads`, `Disk Writes`, `Disk Space Utilization` for Distributor/Ingester rows | 11 EMPTY | **APPINST** (secondary: container) | Same `app_instance` + `container=~"distributor"`/`"ingester"` issue; the containers are `write`. |
| `CPU`, `Memory (workingset)` limit refs | 4 MISS | **CADSPEC** | Replace `container_spec_*` with KSM limits. |
| `Memory (go heap inuse)` Distributor | 1 EMPTY | **JOB** | `job=~"(loki)/.*-distributor"` does not match `loki/loki-write`. Add `|.*-write`. |

---

## Chart bugs / upstream issues

1. **The dashboards are not usable in SimpleScalable mode, although the README says they are.** The upgrade notes (17.x → 18.0.0) state: *“All dashboards, recording rules, and alert rules are now generated from the upstream loki-mixin … This ensures dashboard queries work correctly across all deployment modes (Monolithic, SimpleScalable, Distributed).”* In practice the queries assume a distributed target layout: `job="$namespace/query-frontend"`, `container=~"querier"`, `statefulset="bloom-gateway"`, etc. In SimpleScalable the chart creates only `loki-read`, `loki-write`, `loki-backend` services, and `jobPrefix` (`{{ include "loki.namespace" $ }}/`) yields `loki/loki-read|write|backend`; containers are `read`/`write`/`backend`. This causes the JOB (6) and CONTAINER (3) results and is the secondary blocker in most of the 111 APPINST panels. Fix: make the dashboard selectors mode-aware (map query-frontend/querier → `read`, distributor/ingester → `write`, ruler/index-gateway/compactor → `backend`), or have the ServiceMonitor expose a per-target label derived from `__meta_kubernetes_pod_container_name` / the component label, and select on that.
2. **`app_instance` is assumed on Kubernetes infrastructure metrics (111 EMPTY).** The chart only adds `app_instance` in its own ServiceMonitor (`monitoring.appInstanceLabelName: app_instance`, value `{{ include "loki.fullname" . }}`). cAdvisor (`container_*`), kube-state-metrics (`kube_*`), kubelet and node-exporter series have no such label. Fix: add `metricRelabelings` setting `app_instance` on the kubelet/kube-state-metrics/node-exporter ServiceMonitors, or stop filtering those metrics on `app_instance` in the dashboards (use `namespace`/`cluster`).
3. **`container_spec_*` is dropped by kube-prometheus-stack (26 MISS).** `servicemonitor/kps-kube-prometheus-stack-kubelet` has `metricRelabelings: action: drop, regex: container_spec.*, sourceLabels: [__name__]`. The dashboards must use `kube_pod_container_resource_limits{resource="cpu"|"memory"}` instead (from KSM). Note the test values set no CPU/memory limits on Loki components, so even the KSM replacement is empty until `resources` are configured.
4. **Hard-coded datasource UID `000000134` (4 ERROR).** Inherited from the upstream mixin (`production/loki-mixin/dashboards/dashboard-bloom-gateway.json`, lines 1066/1078/1180; 5 targets) and copied into `templates/monitoring/dashboards/loki-bloom-gateway.yaml`. Only the Bloom Gateway dashboard has non-`${datasource}` UIDs. Replace with `${datasource}`.
5. **Removed metric still used (1 MISS).** `Loki / Operational → Append Failures By Ingester` queries `loki_distributor_ingester_append_failures_total`, which Loki removed (CHANGELOG: *“Add `loki_distributor_ingester_append_timeouts_total`, remove `loki_distributor_ingester_append_failures_total`”*; upgrade guide says the same). Use `loki_distributor_ingester_append_timeouts_total`.
6. **BoltDB-shipper panels remain under the default TSDB schema (14 MISS).** `loki_boltdb_shipper_request_duration_seconds_*` is created by the BoltDB-shipper index client (`pkg/storage/stores/shipper/indexshipper/boltdb/index_client.go`) and is not registered when `store: tsdb`. Reads/Writes should hide the BoltDB row or use `loki_tsdb_shipper_*` / `loki_index_gateway_*`.
7. **Undefined recording rule in Bloom Build.** `Required CPUs to not lag behind` references `loki_cell:bytes:rate1m`, but the chart ships only 18 `cluster_*:loki_request_duration_seconds*` recording rules. Ship the rule or remove the panel.
8. **Feature dashboards are installed unconditionally.** Bloom Build/Bloom Gateway (184 problem panels), Retention, Deletion, Recording Rules and Object Store Thanos are installed even when Bloom, retention, deletion, ruler remote-write and Thanos objstore are disabled. Consider gating dashboard inclusion on the corresponding values.
9. **`or on() vector(0)` masks missing metrics.** `Loki / Deletion → # of Delete Requests (received - processed)` is marked OK although both delete-request metrics are absent. The checker (and Grafana) cannot distinguish this from a real zero.
10. **Lazy counters are expected to be absent on a quiet/healthy cluster.** `loki_ingester_chunks_flushed_total`, `loki_discarded_samples_total`, `loki_compactor_apply_retention_operation_total` and similar `CounterVec`s only export series after the corresponding event occurs. These MISS results are mostly not chart bugs.
11. **Bloom LogQL panels look OK only because of synthetic test data.** The log pusher created streams for `job="loki/bloom-planner"`/`bloom-builder`/`bloom-gateway`, which do not exist in this cluster. Do not read those 9 OK results as evidence that Bloom works.
12. **Object-store rows are always shown.** 63 MISS come from GCS/Azure/Bigtable/Dynamo/Consul clients that a given deployment will never run. Not strictly a bug, but it makes the dashboards noisy; consider hiding rows for unconfigured backends.

---

## Suggested priority

| Priority | Action |
|---|---|
| P1 | Fix the hard-coded datasource UID `000000134` (4 ERROR). |
| P1 | Make `job`/`container` selectors mode-aware (SimpleScalable group names; `loki-read|loki-write|loki-backend`), or expose a per-target label from the ServiceMonitor. Fixes the 6 JOB + 3 CONTAINER EMPTY and unblocks the component panels. |
| P1 | Make `app_instance` available on cAdvisor/KSM/node-exporter (or stop using it there): 111 EMPTY. |
| P1 | Replace `loki_distributor_ingester_append_failures_total` with `..._append_timeouts_total`; remove `loki_cell:bytes:rate1m`. |
| P2 | Replace `container_spec_*` with `kube_pod_container_resource_limits` and document that `resources` must be set (26 MISS). |
| P2 | Gate BoltDB-only panels on the index type (14 MISS). |
| P2 | Gate Bloom, Retention, Deletion, Recording Rules and Object Store Thanos dashboards on the feature flags (184 + 21 + 21 + 7 + 7 problem panels). |
| P3 | Hide backend client rows for object stores that are not configured (63 MISS). |
| P3 | Fix the `or on() vector(0)` false positive and the Bloom planner/builders container copy/paste bug. |

No chart files were modified; only this report was written.

---

## Open questions / data needed

1. **Does Distributed mode work?** Only SimpleScalable was tested. The exact `job="loki/index-gateway"`, `job="loki/bloom-gateway"` selectors would still not match a Distributed release named `loki` (service `loki-index-gateway` → job `loki/loki-index-gateway`), but that is an inference from the ServiceMonitor template, not a measurement. *Data needed:* a run in `--mode Distributed`, or confirmation of the intended `job` label convention for Distributed. Affected: all JOB/CONTAINER selectors, and every component-target panel.
2. **Does cAdvisor still expose `container_spec_*` in this Kubernetes version?** We confirmed kube-prometheus-stack drops them (`regex: container_spec.*`), but we could not scrape the kubelet directly (ports must not be published; Loki pods are distroless). *Data needed:* a raw `/metrics/cadvisor` scrape from a node. Affects the 26 CADSPEC panels. If cAdvisor no longer exports them at all, the KSM replacement is the only fix; if it does, removing the drop rule is an alternative.
3. **Would enabling Bloom in SimpleScalable make the Bloom dashboards work?** Source (`pkg/loki/loki.go`) puts BloomPlanner/BloomBuilder/BloomGateway in the `Backend` group, i.e. container `backend`, job `loki/loki-backend`; the dashboards filter on `job="loki/bloom-planner"` and `container="bloom-builder"`. That implies they would still be EMPTY, but this was not tested. *Data needed:* a SimpleScalable run with `bloom_build.enabled=true` and `bloom_gateway.enabled=true`. Affects 101 BLOOM panels.
4. **Do the BoltDB-shipper request metrics appear with a `boltdb-shipper` schema?** Source registers them in the BoltDB index client, so they should; the test used TSDB only. *Data needed:* a run with `store: boltdb-shipper`. Affects 14 BOLTDB panels.
5. **Do the Recording Rules panels populate with ruler remote write enabled?** Source shows `newWALRegistry()` returns `nullRegistry{}` unless `config.RemoteWrite.Enabled`, so they should; not tested. *Data needed:* `ruler.remote_write.enabled=true` plus a remote-write target and at least one rule group. Affects 8 RULERWAL panels.
6. **Do the Retention/Deletion metrics appear when retention is enabled?** Source gates the delete-request store and the marker/sweeper metrics on the compactor retention configuration; not tested. *Data needed:* a run with a `compactor:` block (`retention_enabled=true`, `delete_request_store=s3`) and `limits_config.retention_period`. Affects 21 RETENTION/DELETION panels.
7. **Does `loki_discarded_samples_total` appear when samples are actually rejected?** It is a lazy `CounterVec` with `reason`/`tenant`/`retention_hours`/`policy`/`format` labels; no series is exported until a rejection happens. *Data needed:* push a line that violates a validation limit. Affects 2 panels.
8. **Is `loki_distributor_ingester_append_failures_total` intentionally kept in the mixin?** The metric is absent from the Loki 3.7.11 source and the CHANGELOG says it was removed. *Data needed:* confirmation from the mixin maintainers whether the dashboard should be updated; until then it is an upstream/refresh bug.
