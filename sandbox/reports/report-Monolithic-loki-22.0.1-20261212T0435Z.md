## Agent run

| model | tokens (approx.) | steps | cost |
|---|---:|---:|---:|
| `opencode/deepseek-v4.1-flash-free` | not recorded per run | - | $0.00 |

Per-run usage was not captured for this report. All agent runs of 2026-12-12 together
(Monolithic, SimpleScalable, aborted Distributed) used about 21.5m tokens in 240 steps (`opencode stats`).

# Grafana dashboard verification — `grafana-community/loki` 22.0.1

## Environment under test

| Item | Value |
|---|---|
| Chart | `loki-22.0.1` (Helm release `loki`, namespace `loki`) |
| Loki version | `3.7.11` |
| Deployment mode | **Monolithic** (`singleBinary.replicas=1`; backend/read/write scaled to 0) |
| Storage | Filesystem (`common.storage.filesystem`), schema `v13` + **TSDB** |
| Bloom | `bloom_build.enabled=false`, `bloom_gateway.enabled=false` |
| Object-store instrumentation | `storage_config.use_thanos_objstore=false` |
| Compactor retention | `retention_enabled=false`, `delete_request_store=""` |
| Ruler | Local storage, no rule groups loaded, `ruler.remote_write.enabled=false` |
| Datasources | Prometheus `uid=prometheus`, Loki `uid=loki` |
| Results file | `/home/agent/workspace/results-Monolithic.json` |
| Sample logs | 7 streams × 40 entries pushed (`push-Monolithic.txt`, HTTP 204) |

All **20 LogQL** panel queries (datasource type `loki`) returned data. All problems below are in **Prometheus** panel queries.

---

## Summary

**13 dashboards, 545 panel queries: 147 OK, 256 MISS, 138 EMPTY, 4 ERROR.**

| Dashboard | OK | MISS | EMPTY | ERROR | Total |
|---|---:|---:|---:|---:|---:|
| Loki / Bloom Build | 5 | 66 | 36 | 0 | 107 |
| Loki / Bloom Gateway | 4 | 53 | 25 | 4 | 86 |
| Loki / Chunks | 22 | 2 | 0 | 0 | 24 |
| Loki / Deletion | 4 | 6 | 2 | 0 | 12 |
| Loki / Logs | 4 | 1 | 5 | 0 | 10 |
| Loki / Object Store Thanos | 0 | 21 | 0 | 0 | 21 |
| Loki / Operational | 45 | 53 | 7 | 0 | 105 |
| Loki / Reads | 35 | 5 | 0 | 0 | 40 |
| Loki / Reads Resources | 2 | 15 | 42 | 0 | 59 |
| Loki / Recording Rules | 0 | 7 | 0 | 0 | 7 |
| Loki / Retention | 7 | 18 | 4 | 0 | 29 |
| Loki / Writes | 17 | 5 | 5 | 0 | 27 |
| Loki / Writes Resources | 2 | 4 | 12 | 0 | 18 |
| **Total** | **147** | **256** | **138** | **4** | **545** |

### Primary cause of every non-OK query

Each non-OK query is assigned one primary cause (some panels have a secondary cause as well; see the per-dashboard notes).

| Cause | MISS | EMPTY | ERROR | Total | Meaning |
|---|---:|---:|---:|---:|---|
| **BLOOM** | 77 | 61 | 0 | **138** | Bloom planner/builder/gateway not deployed; their KPI and resource panels have no series |
| **BACKEND** | 83 | 0 | 0 | **83** | S3/GCS/Azure/Bigtable/Dynamo/Consul client metrics absent because those backends are not configured |
| **APPINST** | 0 | 58 | 0 | **58** | Dashboards filter kubelet/cAdvisor/KSM series on `app_instance`, which those metrics do not have |
| **CADSPEC** | 26 | 0 | 0 | **26** | `container_spec_cpu_quota/period` and `container_spec_memory_limit_bytes` are not exposed by this cAdvisor |
| **OBJSTORE** | 21 | 0 | 0 | **21** | `loki_objstore_bucket_*` needs `storage_config.use_thanos_objstore: true` + a remote bucket |
| **RETENTION** | 16 | 0 | 0 | **16** | Compactor retention is disabled, so marker/sweeper/apply-retention counters are never registered |
| **MONO** | 0 | 12 | 0 | **12** | Component `job`/`container`/`pod` selectors do not match single-binary `loki/loki` / `loki-0` |
| **BOLTDB** | 10 | 0 | 0 | **10** | `loki_boltdb_shipper_request_*` absent under the TSDB schema |
| **RULERWAL** | 7 | 0 | 0 | **7** | Ruler remote-write/WAL metrics absent (`ruler.remote_write.enabled=false`) |
| **DELETION** | 6 | 0 | 0 | **6** | Retention/deletion disabled; delete-request metrics are not registered |
| **NOFLUSH** | 5 | 0 | 0 | **5** | No chunk has flushed yet; lazy `loki_ingester_chunks_flushed_total` has no series |
| **INDEXOP** | 0 | 5 | 0 | **5** | `operation="index_chunk"` is not emitted with TSDB (only `chunk_refs`, `stats`, `label_names`, `volume`) |
| **DS_UID** | 0 | 0 | 4 | **4** | Hard-coded datasource UID `000000134` |
| **RESOURCE** | 0 | 2 | 0 | **2** | Deletion resource panels use `app_instance` on a recording rule and a pod regex that misses `loki-0` |
| **LAZY_DISCARD** | 2 | 0 | 0 | **2** | No samples discarded yet; lazy `loki_discarded_samples_total` has no series |
| **PROMTAIL** | 1 | 0 | 0 | **1** | Promtail custom metric absent (Promtail is not deployed) |
| **LAZY_APPEND** | 1 | 0 | 0 | **1** | Metric was removed upstream; see chart bug 2 |
| **RULES** | 1 | 0 | 0 | **1** | No Loki ruler rule groups loaded |
| **Total** | **256** | **138** | **4** | **398** | |

---

## Per-dashboard findings

### Loki / Bloom Build — 5 OK, 66 MISS, 36 EMPTY

| Problem panels | Queries | Cause | Suggested fix |
|---|---:|---|---|
| Overview/Tasks/Bloom building/Metas/Blocks/Retention: `Overall progress`, `Progress by tenant`, `Tasks`, `Tasks per builder`, `Series per task…`, `Number of bytes…`, `Tasks per tenant`, `Tokens rate`, `tokens/s…`, `Bloom size`, `Chunks indexed`, `Created/Deleted Metas`, `Created/Deleted Blocks`, `Blocks reused`, `Running now?`, `Retention running`, `Retention time`; plus Builder/Planner resource panels (`Required CPUs`, `MB/s per core`, `CPU`, `CPU per pod`, `Memory (workingset)`, `Memory per pod`, `Container restarts…`) | 38 MISS + 36 EMPTY | **BLOOM** (resource panels also have **APPINST**) | Enable `bloom_build.enabled=true` with planner/builder addresses, or do not ship this dashboard while bloom is disabled. For resource panels, also fix `app_instance` (see below). |
| Object Store: `QPS Planner`, `Latency Planner`, `QPS Builder`, `Latency Builder` | 24 MISS | **BACKEND** | Only the configured backend emits these metrics. Monolithic uses filesystem, so no S3/GCS/Azure series exist. Hide the unused backend rows or run with that object store. |
| `Memory (workingset)` C, `Memory per pod (workingset)` C | 4 MISS | **CADSPEC** | Replace `container_spec_memory_limit_bytes` with `kube_pod_container_resource_limits{resource="memory"}`. |

Notes:
- `Required CPUs to not lag behind` also depends on `loki_cell:bytes:rate1m`, a recording rule that is **not defined by the chart's Prometheus rules**, and on `loki_ingester_chunks_flushed_total`, which has no series yet.
- Planner `Memory (workingset)` targets D/E incorrectly use `container=~"bloom-builder"` instead of `bloom-planner` (copy/paste bug; see chart bug 7).

### Loki / Bloom Gateway — 4 OK, 53 MISS, 25 EMPTY, 4 ERROR

| Problem panels | Queries | Cause | Suggested fix |
|---|---:|---|---|
| All Bloom Gateway KPI/resource panels: filter ratios, readiness, restarts, CPU/memory/GC/disk, QPS/latency, queue, processing, cache, bloom store, dequeue | 39 MISS + 25 EMPTY | **BLOOM** (resource panels also **APPINST**) | Enable `bloom_gateway.enabled=true` or hide the dashboard. `Readiness` also needs statefulset `bloom-gateway`, which does not exist. |
| Object Store: `QPS`, `Latency` | 12 MISS | **BACKEND** | Same as Bloom Build object-store rows: only the configured backend emits S3/GCS/Azure metrics. |
| Bloom Recorder: `Found/Skipped/Missing chunks`, `Filtered chunks`, `Found/Skipped/Missing series`, `Filtered series` | 4 ERROR | **DS_UID** | The four targets hard-code datasource UID `000000134`. Replace with `${datasource}` (see chart bug 1). |
| `Memory (workingset)` C, `Memory (heap inuse)` C | 2 MISS | **CADSPEC** | Replace `container_spec_memory_limit_bytes` with `kube_pod_container_resource_limits`. |

### Loki / Chunks — 22 OK, 2 MISS

| Problem panels | Queries | Cause | Suggested fix |
|---|---:|---|---|
| `Chunks Flushed/Second`, `Chunk Flush Reason` | 2 MISS | **NOFLUSH** | No chunk has flushed yet. At check time `loki_ingester_chunks_created_total=8` but `loki_ingester_chunks_flush_requests_total=0`; `loki_ingester_chunks_flushed_total` is a lazy `CounterVec` and only appears after the first flush. Wait for `chunk_idle_period`/`max_chunk_age` (up to ~2 h) or shorten them for testing. This is not a chart bug. |

### Loki / Deletion — 4 OK, 6 MISS, 2 EMPTY

| Problem panels | Queries | Cause | Suggested fix |
|---|---:|---|---|
| Headlines/Churn/Deletion metrics: `Number of Pending Requests`, `Oldest Pending Request Age`, `Delete Requests Received / Day`, `Delete Requests Processed / Day`, `Failures in Loading Delete Requests / Hour`, `Lines Deleted / Sec` | 6 MISS | **DELETION** | Compactor retention/deletion is off (`retention_enabled=false`, `delete_request_store=""`). Enable retention + deletion, or hide the deletion dashboard. |
| `Compactor CPU usage` | 1 EMPTY | **RESOURCE** | Recording rule `node_namespace_pod_container:container_cpu_usage_seconds_total:sum_irate` has no `app_instance`, and `pod=~"...|loki"` does not match `loki-0`. Wait for relabeling and change the pod regex to `loki.*`. |
| `Compactor memory usage (MiB)` | 1 EMPTY | **MONO** | `pod=~"(.*compactor.*|.*-backend.*|loki)"` does not match `loki-0` (regex is anchored). Use `loki.*` or `(.*compactor.*|.*-backend.*|loki.*)`. |

Note: `# of Delete Requests (received - processed)` is reported **OK** only because it wraps both sides in `or vector(0)`; the underlying metrics are absent. Treat that OK as a false positive.

### Loki / Logs — 4 OK, 1 MISS, 5 EMPTY

| Problem panels | Queries | Cause | Suggested fix |
|---|---:|---|---|
| `cpu`, `working set`, `tx`, `rx`, `restarts` | 5 EMPTY | **APPINST** | cAdvisor/kubelet/KSM series lack `app_instance`. Add `metricRelabelings` setting `app_instance=loki` on the kubelet and kube-state-metrics ServiceMonitors, or change these panels to select on `namespace`/`cluster`. |
| `bad words` | 1 MISS | **PROMTAIL** | Requires `promtail_custom_bad_words_total`; Promtail is not deployed in this setup. Deploy Promtail or remove the panel. |

`Log Rate` and `Logs` are OK with the pushed sample streams.

### Loki / Object Store Thanos — 0 OK, 21 MISS

| Problem panels | Queries | Cause | Suggested fix |
|---|---:|---|---|
| Operations/op latency/error panels: `RPS / operation`, `Error rate / operation`, `Transport error rate…`, `Op: Get/GetRange/Exists/Attributes/Upload/Delete` | 21 MISS | **OBJSTORE** | These metrics are only produced by the Thanos objstore client when `storage_config.use_thanos_objstore: true`; this deployment uses `false` + filesystem. Enable thanos objstore with a remote bucket, or hide the dashboard. `loki_objstore_bucket_last_successful_upload_time` is the only objstore metric present and it is still 0. |

### Loki / Operational — 45 OK, 53 MISS, 7 EMPTY

| Problem panels | Queries | Cause | Suggested fix |
|---|---:|---|---|
| `Discarded Lines`, `Discarded Lines Per Interval` | 2 MISS | **LAZY_DISCARD** | No samples have been rejected yet; `loki_discarded_samples_total` is a lazy `CounterVec`. Generate rejected samples or accept no-data. |
| `Append Failures By Ingester` | 1 MISS | **LAZY_APPEND** | Metric removed upstream; use `loki_distributor_ingester_append_timeouts_total` (see chart bug 2). |
| `Chunks Flushed/Sec` (2 refs), `Chunk Flush Reason %` | 3 MISS | **NOFLUSH** | Same as Chunks dashboard: no flush yet. |
| Backend rows: Azure Blob, BoltDB Shipper, Consul, Dynamo, GCS, S3, Big Table (`Latency By Operation`, `Status By Method`, Bigtable `MutateRows/ReadRows/GetTable/ListTables`, Dynamo rates/query pages) | 47 MISS | **BACKEND** | Not-configured backends (Consul/Bigtable/Dynamo/GCS/S3/Azure) and TSDB instead of BoltDB shipper. Hide unused rows or configure the matching backend. Breakdown: Consul 4, Bigtable 16, GCS 4, Dynamo 11, S3 4, Azure 4, BoltDB 4. |
| Distributor/Ingester/Querier `CPU Usage`, `Memory Usage` | 6 EMPTY | **MONO** | `container=~".*distributor.*"` etc. do not match the single-binary container `loki`; CPU also lacks `app_instance`. Add `loki` to the container regex or select the pod. |
| `Container Restarts` | 1 EMPTY | **APPINST** | KSM series lack `app_instance`. |

### Loki / Reads — 35 OK, 5 MISS

| Problem panels | Queries | Cause | Suggested fix |
|---|---:|---|---|
| BoltDB Index row: `QPS`, `Latency` (3 refs), `Per Pod Latency (p99)` | 5 MISS | **BOLTDB** | Schema uses TSDB, so `loki_boltdb_shipper_request_duration_seconds_*` is not emitted. Remove the BoltDB row or use the TSDB equivalents. |

Note: the `Bloom Gateway` row shows data even though bloom is disabled because its job regex includes `|loki`; it is actually displaying monolithic traffic, which may be misleading.

### Loki / Reads Resources — 2 OK, 15 MISS, 42 EMPTY

| Problem panels | Queries | Cause | Suggested fix |
|---|---:|---|---|
| `CPU`, `Memory (workingset)` (cAdvisor + KSM refs), `Disk Reads`, `Disk Writes`, `Disk Space Utilization` across all component rows | 37 EMPTY | **APPINST** | cAdvisor/kubelet/KSM/node-exporter series have no `app_instance`. Add relabeling or change dashboards to use `namespace`/`cluster`. In Monolithic the component `container=` selectors (query-frontend, querier, …) also do not match `container="loki"`. |
| `CPU`, `Memory (workingset)` C refs | 14 MISS | **CADSPEC** | Replace `container_spec_cpu_quota`/`container_spec_cpu_period` and `container_spec_memory_limit_bytes` with `kube_pod_container_resource_limits`. |
| `Memory (go heap inuse)` for Query Frontend, Query Scheduler, Querier, Bloom Gateway, Ruler | 5 EMPTY | **MONO** | These use `job=~"(loki)/.*-query-frontend"` etc. without `|loki`; single-binary job is `loki/loki`. Add `|loki`. Index Gateway/Ingester rows do include `|loki` and are OK. |
| `Rules` (Ruler) | 1 MISS | **RULES** | No Loki ruler rule groups are loaded, so `loki_prometheus_rule_group_rules` / `cortex_prometheus_rule_group_rules` are not emitted. Load rule groups or remove the panel. |

### Loki / Recording Rules — 0 OK, 7 MISS

| Problem panels | Queries | Cause | Suggested fix |
|---|---:|---|---|
| `Appenders Not Ready`, `Samples Appended to WAL per Second`, `Series Created per Second`, `Write Behind`, `Samples Sent per Second`, `WAL Disk Size`, `Pending Samples` | 7 MISS | **RULERWAL** | Ruler remote-write is disabled (`ruler.remote_write.enabled=false`, no clients), so ruler WAL/remote-storage metrics are not registered. Enable ruler remote write/WAL or hide this dashboard. |

### Loki / Retention — 7 OK, 18 MISS, 4 EMPTY

| Problem panels | Queries | Cause | Suggested fix |
|---|---:|---|---|
| Retention/Per Table Marker/Sweeper panels: `Number of times Tables were skipped…`, `Mark Operations Per Status`, `Processed Tables Per Action`, `Modified Tables`, `Marks Creation Rate Per Table`, `Marked Chunks (24h)`, `Mark Table Latency` (3 refs), `Delete Chunks (24h)`, `Delete Latency` (3 refs), `Sweeper Lag`, `Marks Files to Process`, `Delete Rate Per Status` | 16 MISS | **RETENTION** | Compactor retention is disabled. Marker/sweeper/apply-retention metrics are only created when retention is enabled. Enable `compactor.retention_enabled` + `limits_config.retention_period`, or hide the retention sections. |
| `CPU`, `Memory (workingset)` (cAdvisor/KSM refs) | 4 EMPTY | **APPINST** | Same `app_instance` and single-pod selector issue; the `pod=~"...|loki"` regex also misses `loki-0`. |
| `CPU`, `Memory (workingset)` C refs | 2 MISS | **CADSPEC** | Replace `container_spec_*` metrics. |

### Loki / Writes — 17 OK, 5 MISS, 5 EMPTY

| Problem panels | Queries | Cause | Suggested fix |
|---|---:|---|---|
| BoltDB Index row: `QPS`, `Latency` (3 refs), `Per Pod Latency (p99)` | 5 MISS | **BOLTDB** | TSDB schema, so BoltDB shipper request metrics are absent. |
| Index row: `QPS`, `Latency` (3 refs), `Per Pod Latency (p99)` | 5 EMPTY | **INDEXOP** | Queries filter `operation="index_chunk"`, which is only emitted by the BoltDB index writer. With TSDB the observed operations are `chunk_refs`, `stats`, `label_names`, `volume`. Remove the filter, use a TSDB write metric, or hide the Index row. |

### Loki / Writes Resources — 2 OK, 4 MISS, 12 EMPTY

| Problem panels | Queries | Cause | Suggested fix |
|---|---:|---|---|
| `CPU`, `Memory (workingset)` (cAdvisor/KSM refs), `Disk Reads/Writes`, `Disk Space Utilization` for Distributor/Ingester | 11 EMPTY | **APPINST** | Same `app_instance` issue; component `container=` selectors also do not match Monolithic `container="loki"`. |
| `CPU`, `Memory (workingset)` C refs | 4 MISS | **CADSPEC** | Replace `container_spec_*` metrics. |
| `Memory (go heap inuse)` Distributor | 1 EMPTY | **MONO** | `job=~"(loki)/.*-distributor"` omits `|loki`. Ingester row includes `|loki` and is OK. |

---

## Chart bugs / upstream issues

1. **Hard-coded datasource UID (clear bug).** In `production/loki-mixin-compiled/dashboards/loki-bloom-gateway.json`, five targets use `"uid": "000000134"` instead of `${datasource}`. On this Grafana it produces `Data source not found: uid='000000134'` for 4 visible targets. Replace the literal UID with `${datasource}`.

2. **Removed metric still used by the Operational dashboard (clear bug).** `Loki / Operational → Append Failures By Ingester` queries `loki_distributor_ingester_append_failures_total`. Loki's own upgrade notes say this metric was removed in favour of `loki_distributor_ingester_append_timeouts_total`. The dashboard should use the new metric.

3. **`container_spec_*` metrics are stale (26 MISS).** `container_spec_cpu_quota`, `container_spec_cpu_period`, and `container_spec_memory_limit_bytes` are not exposed by the cAdvisor version scraped here (Kubernetes 1.35 / kube-prometheus-stack). Resource panels should use `kube_pod_container_resource_limits{resource="cpu"}` and `...{resource="memory"}`.

4. **`app_instance` is assumed on Kubernetes infrastructure metrics (58 EMPTY).** Chart dashboards were rewritten from `cluster` to `app_instance`, but only the Loki `ServiceMonitor` adds `app_instance`. cAdvisor, kube-state-metrics, node-exporter and kubelet series do not have it. Either the chart must ship the relabeling for those scrapers, or the dashboards must keep using `cluster`/`namespace`.

5. **Monolithic mode is not consistently supported by the dashboards.** Examples:
   - `Memory (go heap inuse)` job selectors for query-frontend/scheduler/querier/ruler/bloom-gateway use `job=~"(loki)/.*-…"` without the `|loki` alternative that the index-gateway/ingester rows have.
   - Resource panels hard-code distributed container names (`query-frontend`, `querier`, `ingester`, `distributor`, …), while the single binary runs as `container="loki"`.
   - Deletion/Retention use `pod=~"...|loki"`, which does not match the actual pod name `loki-0`.
   The chart should generate mode-aware selectors or include `loki`/`loki.*` alternatives everywhere.

6. **TSDB is the default schema, but the dashboards still contain BoltDB-only panels.** `loki_boltdb_shipper_request_duration_seconds_*` (Reads/Writes) and `operation="index_chunk"` only apply to the BoltDB shipper/index. With TSDB these panels are permanently empty. Gate them on the index type or remove them.

7. **Bloom Build copy/paste bug.** In the Planner `Memory (workingset)` panel, targets D/E select `container=~"bloom-builder"` instead of `bloom-planner` (verified in `production/loki-mixin-compiled/dashboards/loki-bloom-build.json`). Even with bloom enabled, those two series would show builder memory under the planner row.

8. **Undefined recording rule in Bloom Build.** `Required CPUs to not lag behind` references `loki_cell:bytes:rate1m`, but no rule with that name is shipped by the chart (the deployed Prometheus rule groups contain only Loki request-duration rules). The panel can never work without an externally defined rule.

9. **Feature dashboards are shipped without gating.** Bloom Build/Gateway, Retention, Deletion and Recording Rules dashboards are installed even when bloom is disabled, retention is disabled, and ruler remote write is off. Consider conditional dashboard inclusion (or documented “requires …” gating) so users do not see large numbers of empty/error panels by default.

10. **`or vector(0)` masks missing metrics.** At least `Loki / Deletion → # of Delete Requests (received - processed)` is marked OK although both underlying delete-request metrics are absent. The checker (and Grafana) cannot distinguish that from a real zero.

11. **Lazy counters are expected to be missing on a quiet/healthy cluster.** `loki_ingester_chunks_flushed_total`, `loki_discarded_samples_total`, `loki_distributor_ingester_append_timeouts_total`-style counters, and retention counters only appear after the corresponding event occurs. These MISS results are mostly not chart bugs; they need traffic/failures or time (first chunk flush) to populate.

---

## Suggested priority

| Priority | Action |
|---|---|
| P1 | Fix the hard-coded datasource UID `000000134` (4 ERROR queries). |
| P1 | Replace `loki_distributor_ingester_append_failures_total` with `loki_distributor_ingester_append_timeouts_total`. |
| P1 | Make `app_instance` available on cAdvisor/KSM/node-exporter metrics, or stop using it there (58 EMPTY queries). |
| P2 | Replace `container_spec_*` with `kube_pod_container_resource_limits` (26 MISS). |
| P2 | Make selectors mode-aware so Monolithic `loki/loki` and pod `loki-0` match (12 EMPTY + parts of RESOURCE/RETENTION). |
| P2 | Gate BoltDB-only and `index_chunk` panels on TSDB vs BoltDB shipper (10 MISS + 5 EMPTY). |
| P3 | Gate Bloom, Retention, Deletion and Recording Rules dashboards on the corresponding feature flags. |
| P3 | Fix the Bloom Build planner `bloom-builder` selectors and the undefined `loki_cell:bytes:rate1m` rule. |

No chart files were modified; this report is the only artifact written.
