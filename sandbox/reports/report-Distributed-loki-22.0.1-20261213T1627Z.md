## Agent run

| model | tokens (approx.) | steps | cost |
|---|---:|---:|---:|
| `opencode/deepseek-v4.1-flash-free` | 12.5m | 140 | $0.00 |

Requested model: `opencode/deepseek-v4.1-flash-free`. Source: `opencode stats` before/after the run.

# Loki Helm chart dashboards — verification report

**Chart:** `grafana-community/loki` **22.0.1** (appVersion **3.7.11**, revision 4)
**Mode:** **Distributed** (k3d, `namespace=loki`)
**Storage:** SeaweedFS S3 (`http://seaweedfs.loki-storage.svc.cluster.local:8333`), schema **v13 / TSDB**, `auth_enabled: false`, RF=1
**Components running:** canary, chunks-cache, compactor, distributor, gateway (nginx), index-gateway, ingester, querier, query-frontend, query-scheduler, results-cache, ruler
**Not deployed:** bloom-gateway, bloom-planner, bloom-builder, pattern-ingester, `read`, `write`, `backend` (monolithic-style) pods, promtail

## 1. Method

* Source of results: `results-Distributed.json` — 545 queries (220 individual panel targets) over 13 dashboards, produced by `check_dashboards.py` after `push_sample_logs.py`.
* Every target was classified as **OK** (series returned), **MISS** (a referenced metric **or** Loki stream label does not exist even without filters), **EMPTY** (metrics exist, but the label filters/values exclude them) or **ERROR** (query or datasource error).
* For every MISS the referenced metric was cross-checked against the **union of `/metrics` snapshots of all Loki pods** (`/tmp/lokimetrics/*.txt`, 593 distinct metric names) — i.e. against what the targets actually expose.
* Relabeling audit: `metricRelabelings`/`relabelings` of **all** ServiceMonitors and PodMonitors, `spec.remoteWrite` of the Prometheus CR, and the effective config via `/api/v1/status/config`.
* Datasource audit: Grafana `/api/datasources` → `Prometheus` (`uid=prometheus`, default) and `Loki` (`uid=loki`).
* The chart and its sources were **not modified**.

## 2. Summary

| Dashboard | queries | OK | MISS | EMPTY | ERROR | distinct panels |
|---|---:|---:|---:|---:|---:|---:|
| Loki / Bloom Build | 107 | 5 | 58 | 44 | 0 | 36 |
| Loki / Bloom Gateway | 86 | 4 | 47 | 31 | **4** | 41 |
| Loki / Chunks | 24 | **24** | 0 | 0 | 0 | 14 |
| Loki / Deletion | 12 | 5 | 6 | 1 | 0 | 12 |
| Loki / Logs | 10 | 4 | 1 | 5 | 0 | 10 |
| Loki / Object Store Thanos | 21 | 0 | 21 | 0 | 0 | 9 |
| Loki / Operational | 105 | 53 | 46 | 6 | 0 | 48 |
| Loki / Reads | 40 | 30 | 5 | 5 | 0 | 3* |
| Loki / Reads Resources | 59 | 6 | 15 | 38 | 0 | 7* |
| Loki / Recording Rules | 7 | 0 | 7 | 0 | 0 | 7 |
| Loki / Retention | 29 | 8 | 17 | 4 | 0 | 21 |
| Loki / Writes | 27 | 22 | 5 | 0 | 0 | 5* |
| Loki / Writes Resources | 18 | 3 | 4 | 11 | 0 | 7* |
| **Total** | **545** | **164** | **232** | **145** | **4** | **220** |

\* repeated panel titles (one per row) collapse in this count; the row is part of the identification in the tables below.

### Root-cause distribution of the 381 non-OK queries

| Cause | MISS | EMPTY |
|---|---:|---:|
| Bloom build/gateway components not deployed (`bloomGateway.enabled=false`, `loki.bloom_build.enabled=false`) | 75 | 87 |
| `app_instance` matcher on kubelet / cAdvisor / kube-state-metrics series (chart dashboard defect) | – | 52 |
| `container_spec_*` dropped by default kube-prometheus-stack kubelet relabeling | 26 | – |
| Storage backend not in use (GCS/Azure/Bigtable/DynamoDB/Consul; this install uses S3) | 63 | – |
| Thanos object-store metrics, `loki.storage.use_thanos_objstore=false` | 21 | – |
| Retention disabled (Loki default `retention_enabled=false`) | 15 | – |
| BoltDB-shipper index metrics, schema is TSDB | 14 | – |
| Ruler WAL metrics: `ruler.remote_write` disabled (default) → `nullRegistry` | 7 | – |
| No deletion/delete-request store configured | 6 | – |
| Hardcoded datasource uid `000000134` | 4 (ERROR) | – |
| `loki_discarded_samples_total` is a CounterVec with no children (no discards) | 2 | – |
| `loki_distributor_ingester_append_failures_total` no longer exists | 1 | – |
| Promtail not deployed by this chart | 1 | – |
| No ruler rule groups loaded | 1 | – |
| No PVC / kubelet volume metrics (no PVCs in this install) | – | 3 |
| Idle/zero-activity: `rate(...)==0` with `> 0`, `0/0` ratio, bloom prefilter counters all 0 | – | 3 |
| **Sum** | **232** | **145** |

Notes on the two largest EMPTY buckets: the 87 bloom EMPTY queries include 5 “container restarts” targets in the bloom dashboards (they would also be empty because nothing has restarted), and the 52 `app_instance` queries include 2 “restarts” targets with the same caveat (`increase(kube_pod_container_status_last_terminated_reason[30m]) > 0` → no terminations). Of the 52, 26 were re-run without `app_instance` and returned data; the rest additionally depend on components/objects that do not exist (e.g. bloom containers, PVCs).

## 3. Cross-checks that ruled out data loss

| Check | Result |
|---|---|
| Loki ServiceMonitor | only `relabelings` (`job: loki/$1`, `app_instance: loki`); **no** `metricRelabelings` |
| All SM/PM `metricRelabelings` | kube-prometheus-stack defaults only (kubelet drops `container_spec.*`, some `container_fs_*`, `container_cpu_cfs_*`, apiserver/CSI histogram buckets). No rule matches `loki_*`. |
| Prometheus `remoteWrite` | **none configured** (no `writeRelabelConfigs` to audit) |
| Effective Prometheus config | no `loki_*` drops; only the kubelet ServiceMonitor drops `container_spec.*` |
| Missing metrics vs pod `/metrics` | every MISS metric is absent from the union of all Loki pods' `/metrics` → **not** lost by relabeling/scrape config |
| Datasources | `Prometheus` uid `prometheus` (default), `Loki` uid `loki`; no datasource `000000134` |

So all MISS are either (a) series the current Loki never exposes in this configuration, or (b) a wrong/missing metric name or matcher in the dashboard. No metric was dropped on the way into Prometheus.

## 4. What looks like a chart bug

These are defects in the dashboards/rules that the chart ships (not configuration issues):

1. **`app_instance` is applied to Kubernetes metrics** (`charts/loki/hack/sync_grafana_dashboards.py`, lines 120–128: `cluster=~"$cluster"` → `app_instance=~"$app_instance"` unconditionally). Upstream uses `cluster` as the *Loki instance* selector, which the Loki mixin injects into Loki's own metrics. The chart injects `app_instance="loki"` only in its own ServiceMonitor `relabelings`, so it exists on `loki_*`/`go_*` series but **never** on kubelet/cAdvisor/kube-state-metrics series. Every panel that combines k8s metrics with that selector is permanently empty. Removing the matcher makes **26 EMPTY queries** return data (e.g. `Loki / Logs | cpu`, all `Reads/Writes Resources | CPU`/`Memory (workingset)`, `Retention | CPU`, `Deletion | Compactor CPU usage`, `Operational | CPU Usage`).
2. **Hardcoded datasource uid `000000134`** in `loki-bloom-gateway.yaml` (5 occurrences) → 4 queries fail with *"Data source not found"* (the fifth target is `"hide":true`). The dashboard also carries a `${datasource}` variable, which the other 5 targets use. Panels: *Found/Skipped/Missing chunks*, *Filtered chunks*, *Found/Skipped/Missing series*, *Filtered series*.
3. **Hardcoded namespace-less job** in `loki-bloom-gateway.yaml`: `loki_index_gateway_prefilter_chunks_sum{job="loki/index-gateway"}` (panel *Filter ratio - Index Gateway by route*) while every other target uses `job="$namespace/…"`. On a release outside namespace `loki` the panel can never match.
4. **Contradictory matcher** in `loki-bloom-build.yaml`: the S3 target of *Latency Planner* (ref F) is `…{app_instance="loki", job="$namespace/bloom-planner", job=""}` — a duplicated `job` label in one selector, so the query can never return anything. The same defect exists in the upstream mixin (`dashboard-bloom-build.json`).
5. **Missing recording rule `loki_cell:bytes:rate1m`**: referenced by *Bloom Build → Required CPUs to not lag behind*, but `templates/monitoring/rules/loki_rules.yaml` defines 18 recording rules and none of them produces it; the rule is also absent from the v3.7.11 mixin sources. The panel is unusable even with bloom enabled unless the rule is added.
6. **Stale metric names** kept in dashboards after Loki changes:
   * `loki_distributor_ingester_append_failures_total` — removed; `pkg/distributor/distributor.go` now registers `loki_distributor_ingester_appends_total` and `loki_distributor_ingester_append_timeouts_total` (Operational → *Append Failures By Ingester*).
   * `loki_boltdb_shipper_request_duration_seconds_*` — not emitted with the TSDB index (the TSDB equivalents are `loki_tsdb_shipper_*`); used by the **BoltDB Index** rows in Reads/Writes and by Operational → *Latency By Operation* / *Status By Method*.
   * `loki_boltdb_shipper_retention_*` — only instantiated when retention is enabled (`pkg/compactor/compactor.go` guards `initDeletes`/sweeper creation with `cfg.RetentionEnabled`).
7. **Dashboards are not gated by the values that make them meaningful** — bloom dashboards are always deployed although `bloomGateway.enabled=false` / `loki.bloom_build.enabled=false`; the *Object Store Thanos* dashboard is always deployed although `loki.storage.use_thanos_objstore=false`; *Recording Rules* is always deployed although `ruler.remote_write.enabled=false`; *Deletion*/*Retention* panels are always deployed although retention is off.
8. **Promtail panel** (*Logs → bad words*, `promtail_custom_bad_words_total`) — the chart does not deploy Promtail, so the panel only works if the user installs it separately.
9. **`Latency Planner` panel targets the builder job** — panel id 128 in the bloom-build dashboard is titled *Latency Planner* but several targets use `job="$namespace/bloom-builder"` (inherited from the mixin).

## 5. Problems per dashboard

Legend: **MISS** = referenced metric/stream label absent everywhere; **EMPTY** = metric exists but filters/values select nothing; *unconfirmed* = cause not fully proven from cluster/source.

### Loki / Bloom Build — 5 OK / 58 MISS / 44 EMPTY

| Panel (refIds) | Status | Cause | Suggested fix |
|---|---|---|---|
| Overall progress (D), Progress by tenant (D), Tasks (A–D), Tasks per builder (A,C,D), Series per task (A–D), Bytes added to blocks (A–C), Tasks per tenant (A–C), Tokens rate (B,C), tokens/s by collision type (B), Bloom size (D–F), Chunks indexed (B), MB/s per core (B), Created/Deleted Metas, Created/Deleted Blocks, Blocks reused, Running now?, Retention running/time | MISS | `loki_bloomplanner_*`, `loki_bloombuilder_*`, `loki_bloom_*` metrics do not exist: no bloom-builder/planner pods in Distributed mode with `bloom_build.enabled=false`, `bloomGateway.enabled=false` | Enable bloom building/gateway, or template these dashboards only when `loki.bloom_build.enabled`/`bloomGateway.enabled` are true |
| CPU, CPU per pod, Memory (workingset), Memory per pod | EMPTY | `app_instance` on cAdvisor series **and** `container=~"bloom-builder|bloom-planner"` matches no container (no bloom pods) | Remove `app_instance`; gate dashboard on bloom being enabled |
| Container restarts, Container restarts reason per pod | EMPTY | `kube_pod_container_status_restarts_total` / `…_last_terminated_reason` with `app_instance` and bloom containers; no bloom pods and no restarts | Gate the panels; remove `app_instance` |
| Memory (workingset) (C), Memory per pod (C), Required CPUs (part) | MISS | `container_spec_memory_limit_bytes` / `container_spec_cpu_*` dropped by kube-prometheus-stack kubelet `metricRelabelings` (`regex: container_spec.*`) | Use `kube_pod_container_resource_limits{resource="cpu"\|"memory"}` (kube-state-metrics) or document that kps defaults break these panels |
| QPS Planner (B), Latency Planner (D–F), QPS Builder (B), Latency Builder (D–F) — GCS and Azure targets | MISS | panels carry one target per backend: `loki_gcs_request_duration_seconds_*` and `loki_azure_blob_request_duration_seconds_*` do not exist (backend is S3) | Hide backend-specific targets or select the S3 equivalent |
| QPS Planner (B), Latency Planner (D–F), QPS Builder (B), Latency Builder (D–F) — S3 targets | EMPTY | `loki_s3_request_duration_seconds_*` exists (real S3 traffic), but filtered by `job="loki/bloom-planner"` / `job="loki/bloom-builder"`, and no bloom pods run | Same as above: gate on bloom being enabled |
| Latency Planner (F, S3 target) | EMPTY | selector contains `job="$namespace/bloom-planner", job=""` (duplicate label, §4.4) — can never match even with bloom enabled | Remove the empty `job=""` matcher (also fix upstream mixin) |
| Required CPUs to not lag behind (A,C) | EMPTY | `app_instance` on `container_cpu_usage_seconds_total`, and `container="bloom-builder"` matches nothing | Remove `app_instance` |
| Required CPUs to not lag behind (B) | MISS | `loki_cell:bytes:rate1m` recording rule not shipped (see §4.5), plus `loki_bloombuilder_chunk_series_size_sum` (bloom not running) | Ship the recording rule; enable bloom |
| Latency Planner (panel id 128) | *unconfirmed* | Panel is titled “Planner” but several targets use `job="$namespace/bloom-builder"`; only visible once bloom runs | Verify intended job per panel; fix in mixin |

### Loki / Bloom Gateway — 4 OK / 47 MISS / 31 EMPTY / 4 ERROR

| Panel (refIds) | Status | Cause | Suggested fix |
|---|---|---|---|
| Found/Skipped/Missing chunks (A), Filtered chunks (B), Found/Skipped/Missing series (A), Filtered series (B) | **ERROR** | hardcoded datasource uid `000000134`; Grafana only has `prometheus` | Replace with `${datasource}` (§4.2) |
| Filter ratio - Bloom Gateway (server) (A,B), Filter ratio (A,B), Filter ratio - Index Gateway (client) (A,B), Data skipped because they don't match any bocks (A,B) | MISS | `loki_bloom_gateway_*`, `loki_bloom_recorder_*` absent — bloom gateway not deployed | Gate dashboard on `bloomGateway.enabled` |
| Readiness (B,D) | EMPTY | `kube_statefulset_replicas/_status_replicas_ready{statefulset="bloom-gateway"}` + `app_instance` (kube-state-metrics has no `app_instance`), and the statefulset does not exist | Remove `app_instance`; hide when bloom gateway disabled |
| CPU (A–C), Memory (workingset) (A,B), Memory (heap inuse) (B,D) | EMPTY | `app_instance` on kubelet/cAdvisor series and `container=~"bloom-gateway"` matches no container (bloom gateway not deployed) | Remove `app_instance`; hide the row when disabled |
| Container restarts (C) | EMPTY | `increase(kube_pod_container_status_restarts_total{…}) > 0` — no restarts, and no bloom-gateway pods | Expected; gate the row |
| Disk reads (D), Disk writes (D), Disk reads/writes (A,D) | EMPTY | `container_fs_*{container="bloom-gateway"}` — no such container (`Cluster > Disk reads/writes` also mixes node-exporter and kubelet `instance` labels) | Gate the row; fix the join |
| Memory (workingset) (C), Memory (heap inuse) (C) | MISS | `container_spec_*` dropped by kps default (§4 note) | Use kube-state-metrics limits |
| GC rate (B), GC duration (A), GC pauses (A,B), QPS (A,B), QPS per Pod (B), Latency (A–D), Per Pod Latency (B), Average item size (A) | EMPTY | `go_*`/`loki_request_*` filtered by `job="$namespace/bloom-gateway"` (and `route=~bloom…`); no bloom-gateway job exists | Gate/hide when bloom gateway disabled |
| Queue Size/latency, Inflight tasks, Processing time, Block query latency, Tasks dequeued, Worker Iterations, Cache size/rate, Hit/Miss ratio, Average item size, Bloom Store, Block download queue, Dequeue duration/count | MISS | `loki_bloomgateway_*` / `loki_bloom_*` worker/cache/store metrics — bloom gateway not deployed | Gate dashboard on `bloomGateway.enabled` |
| QPS (A), Latency (A–C) — GCS/Azure targets | MISS | `loki_gcs_*` / `loki_azure_blob_*` request metrics; backend is S3 | Hide backend-specific targets |
| Filter ratio - Index Gateway by route (A) | EMPTY | `loki_index_gateway_prefilter_chunks_sum`/`postfilter_chunks_sum` exist but are 0 (bloom gateway disabled → no pre/post filtering); also hardcoded `job="loki/index-gateway"` | Gate on bloom; use `job="$namespace/.*-index-gateway"` |

### Loki / Operational — 53 OK / 46 MISS / 6 EMPTY

| Panel (refIds) | Status | Cause | Suggested fix |
|---|---|---|---|
| Discarded Lines (A), Discarded Lines Per Interval (A) | MISS | `loki_discarded_samples_total` is a `CounterVec` (5 labels) registered with **no children** — no sample was ever discarded (no rate-limit rejections with `fake` tenant) | Expected on idle cluster; panel could use `... or vector(0)` |
| Append Failures By Ingester (A) | MISS | `loki_distributor_ingester_append_failures_total` removed; only `loki_distributor_ingester_appends_total` / `..._append_timeouts_total` exist | Replace with `rate(loki_distributor_ingester_append_timeouts_total[...])` (or remove) |
| Latency By Operation (A–C), Status By Operation, Status By Method (A), Failure Rate, Consumed Capacity Rate, Throttled Rate, Dropped Rate, Query Pages | MISS | Consul / Bigtable / GCS / Azure / DynamoDB metrics (`loki_consul_*`, `loki_bigtable_*`, `loki_gcs_*`, `loki_azure_blob_*`, `loki_dynamo_*`) — backend not in use (S3) | Hide backend-specific rows or make them conditional |
| Latency By Operation (A–C), Status By Method (A) (BoltDB block) | MISS | `loki_boltdb_shipper_request_duration_seconds_*` not emitted with TSDB index (schema v13) | Use `loki_tsdb_shipper_*` or hide the BoltDB block |
| Container Restarts (B), CPU Usage (A×3) | EMPTY | `app_instance="loki"` on kube-state-metrics/cAdvisor series; the restarts panel additionally has `> 0` and nothing has restarted | Remove `app_instance` (§4.1) |
| Streams Created/Sec (A) | EMPTY | `loki_ingester_streams_created_total{tenant="fake"}` exists but `rate(...)` is 0 (and the query has `> 0`) — no new streams in the window | Expected for the synthetic load |
| Chunks Flushed/Sec (B) | EMPTY | dedupe ratio `deduped/ingested` = 0/0 (both rates 0 in the window) | Expected on idle cluster |

### Loki / Reads — 30 OK / 5 MISS / 5 EMPTY

| Row / panel (refIds) | Status | Cause | Suggested fix |
|---|---|---|---|
| **Bloom Gateway** row: QPS (A), Latency (A–C), Per Pod Latency (A) | EMPTY | `job=~(loki)/(.*-bloom-gateway\|.*-backend\|loki)` and `route=~bloom…`; no bloom-gateway job exists | Hide the row when `bloomGateway.enabled=false` |
| **BoltDB Index** row: QPS (A), Latency (A–C), Per Pod Latency (A) | MISS | `loki_boltdb_shipper_request_duration_seconds_*` (index is TSDB; `loki_tsdb_shipper_*` is what the TSDB Index row uses and that row is OK) | Hide the BoltDB row for `schema=v13/tsdb` |

All other rows (Frontend, Querier, Ingester, Ingester–Zone Aware, Index Gateway, TSDB Index) are OK — the recording rule `cluster_job_route:…` exists and the `$namespace/.*-query-frontend` substitutions match the Distributed job names.

### Loki / Writes — 22 OK / 5 MISS

| Row / panel (refIds) | Status | Cause | Suggested fix |
|---|---|---|---|
| **BoltDB Index** row: QPS (A), Latency (A–C), Per Pod Latency (A) | MISS | same as Reads: BoltDB-shipper index metrics are not exposed with TSDB (schema v13) | Hide the BoltDB row / use `loki_tsdb_shipper_*` |

All other rows (Distributor, Distributor–Structured Metadata, Ingester–Zone Aware, Ingester, Index) are OK.

### Loki / Reads Resources — 6 OK / 15 MISS / 38 EMPTY

Rows: Query Frontend, Query Scheduler, Querier, Index Gateway, Bloom Gateway, Ingester, Ruler.

| Panels (refIds) | Status | Cause | Suggested fix |
|---|---|---|---|
| `CPU` usage (A) and `Memory (workingset)` (A) in every row | EMPTY | `app_instance=~"loki"` on cAdvisor series (`container_cpu_usage_seconds_total`, `container_memory_working_set_bytes`) | Remove the `app_instance` matcher (§4.1) |
| `CPU` (B) — `min(container_spec_cpu_quota / container_spec_cpu_period)` and `Memory (workingset)` (B) — `min(container_spec_memory_limit_bytes > 0)` in every row | MISS | `container_spec_*` dropped by kube-prometheus-stack kubelet ServiceMonitor (`metricRelabelings: regex: container_spec.*`). Additionally this install sets **no requests/limits** on Loki pods (`kubectl get deploy … -o jsonpath resources` → `{}`), so even `kube_pod_container_resource_requests` exists only for `memcached` | Use `kube_pod_container_resource_limits{resource="cpu"\|"memory"}` and set requests/limits in values |
| `Disk Writes` (A), `Disk Reads` (A) in Querier / Index Gateway rows | EMPTY | the query `sum by(instance, device)(rate(node_disk_*)) + ignoring(pod) group_right()(…container_fs_*…*0)`: `node_disk_*` comes from node-exporter (`instance=172.18.0.2:9100`), `container_fs_*` from kubelet (`instance=172.18.0.2:10250`); no `instance` matches → empty join. (Device labels also differ: `vda` vs `/dev/vdc`.) | Join on `node`/`pod` (e.g. `label_replace(…, "instance", "$1", "instance", "([^:]+).*")`) or use `container_fs_*` only |
| `Disk Space Utilization` (A) | EMPTY | `kubelet_volume_stats_used_bytes` — there are **no PVCs** at all in the cluster (Loki uses `emptyDir` + S3), so the metric family has 0 series | Expected; panel needs PVCs |
| `Memory (go heap inuse)` (A) in Bloom Gateway row | EMPTY | `go_memstats_heap_inuse_bytes{job=~"(loki)/.*-bloom-gateway"}` — no bloom-gateway pods; `app_instance` also wrong | Hide the Bloom Gateway row when not enabled |
| `Rules` (A) in Ruler row | MISS | `loki_prometheus_rule_group_rules` / `cortex_prometheus_rule_group_rules` are only created per tenant/rule-group when rules are loaded; none configured | Expected without rules; panel shows nothing |

### Loki / Writes Resources — 3 OK / 4 MISS / 11 EMPTY

Rows: Distributor, Ingester.

| Panels (refIds) | Status | Cause | Suggested fix |
|---|---|---|---|
| `CPU` (A), `Memory (workingset)` (A), `Disk Writes` (A), `Disk Reads` (A), `Disk Space Utilization` (A) | EMPTY | same as Reads Resources: `app_instance` on cAdvisor/kubelet series; `instance` mismatch in the disk join; no PVCs | Remove `app_instance`; fix the join; drop the PVC panel without PVCs |
| `CPU` (B) `container_spec_cpu_*`, `Memory (workingset)` (B) `container_spec_memory_limit_bytes` | MISS | `container_spec.*` dropped by kps defaults | kube-state-metrics limits |
| `In-memory streams` | OK | – | – |
| `Memory (go heap inuse)` | OK | – | – |

### Loki / Retention — 8 OK / 17 MISS / 4 EMPTY

| Panels (refIds) | Status | Cause | Suggested fix |
|---|---|---|---|
| Mark Operations Per Status, Processed Tables Per Action, Modified Tables, Marks Creation Rate, Marked Chunks (24h), Mark Table Latency (A–C), Delete Chunks (24h), Delete Latency (A–C), Sweeper Lag, Marks Files to Process, Delete Rate Per Status | MISS | **Retention is disabled**: Loki default `compactor.retention-enabled=false` (`pkg/compactor/config.go:55`), chart/values never set it, compactor config has no `retention_enabled`. Consequences: `loki_compactor_apply_retention_operation_total` is a CounterVec whose children are only created when a retention run happens (`pkg/compactor/tables_manager.go:235`) → family absent; the `loki_boltdb_shipper_retention_*` families are constructed only inside `if cfg.RetentionEnabled` (`pkg/compactor/compactor.go` → `initDeletes`/`NewSweeper`) → absent. Evidence: `loki_compactor_apply_retention_last_successful_run_timestamp_seconds=0`, `…_duration_seconds=0`, while `loki_boltdb_shipper_compact_tables_operation_total` has data (compaction runs, retention does not) | Enable compactor retention (`retention_enabled: true`, and a `delete_request_store` for deletes), or gate the dashboard on retention being enabled |
| `CPU` (A), `Memory (workingset)` (A) | EMPTY | `app_instance` on cAdvisor series | Remove `app_instance` |
| `CPU` (B), `Memory (workingset)` (B) | MISS | `container_spec_*` kps drop | kube-state-metrics limits |

### Loki / Deletion — 5 OK / 6 MISS / 1 EMPTY

| Panels (refIds) | Status | Cause | Suggested fix |
|---|---|---|---|
| Number of Pending Requests, Oldest Pending Request Age, Delete Requests Received / Day, Delete Requests Processed / Day, Failures in Loading Delete Requests / Hour, Lines Deleted / Sec | MISS | deletion processing not configured: `loki_compactor_pending_delete_requests_count`, `…delete_requests_*`, `…load_pending_requests_attempts_total`, `…deleted_lines` are registered in `initDeletes` only when retention is enabled and a delete-request store exists; neither is set (config has no `delete_request_store`) | Set `compactor.delete_request_store` + `retention_enabled: true`, or gate the dashboard |
| Compactor CPU usage (A) | EMPTY | `node_namespace_pod_container:…:sum_irate{app_instance=~"loki"}` — recording rule exists, but `app_instance` selector filters everything out | Remove `app_instance` |

### Loki / Logs — 4 OK / 1 MISS / 5 EMPTY

| Panels (refIds) | Status | Cause | Suggested fix |
|---|---|---|---|
| cpu, working set, tx, rx | EMPTY | `app_instance="loki"` on cAdvisor series (Loki's own pods have no `app_instance`); removing the matcher returns 12 pods | Remove `app_instance` |
| restarts | EMPTY | `increase(kube_pod_container_status_last_terminated_reason[30m]) > 0` + `app_instance` on kube-state-metrics; no container has terminated in the window | Remove `app_instance`; the panel will stay empty until a restart happens |
| bad words | MISS | `promtail_custom_bad_words_total` — Promtail is not part of this chart | Remove/annotate the panel, or ship a Promtail dashboard separately |

All 20 LogQL targets (Logs → Log Rate / Logs; the error/log-volume panels in both bloom dashboards, Operational, Deletion and Retention) are **OK** — the pushed sample streams match the dashboards' stream selectors.

### Loki / Chunks — 24 OK

No problems. All `loki_chunk_store_*`, `loki_ingester_chunks_*` panels return data.

### Loki / Recording Rules — 0 OK / 7 MISS

| Panels (refIds) | Status | Cause | Suggested fix |
|---|---|---|---|
| Appenders Not Ready, Samples Appended to WAL per Second, Series Created per Second, Write Behind, Samples Sent per Second, WAL Disk Size, Pending Samples | MISS | `loki_ruler_wal_*` metrics are not registered: `pkg/ruler/registry.go` returns `nullRegistry{}` when `config.RemoteWrite.Enabled` is false, and `ruler.remote_write.enabled` defaults to **false** (chart does not enable it). Ruler is up but exposes only `loki_ruler_clients`, `loki_ruler_managers_total`, `loki_ruler_ring_check_errors_total`, `loki_ruler_sync_rules_total`. Also no rule groups exist, so even `loki_prometheus_rule_group_rules` is absent | Enable ruler remote-write (or accept that the dashboard is N/A); dashboards should be gated on `ruler.remote_write.enabled` |

### Loki / Object Store Thanos — 0 OK / 21 MISS

| Panels (refIds) | Status | Cause | Suggested fix |
|---|---|---|---|
| RPS / operation, Error rate / operation, Transport error rate, Op: Get/GetRange/Exists/Attributes/Upload/Delete (each A–C) | MISS | `loki.storage.use_thanos_objstore` is **false** (chart default, `values.yaml` ~746). Thanos objstore operation counters/histograms are only created on operation by the instrumented bucket (`pkg/storage/bucket/client.go`, `objstore.WrapWith`), and only the eagerly-created `loki_objstore_bucket_last_successful_upload_time{bucket=""}` gauge exists. Real S3 traffic is on the legacy client metrics: `loki_s3_request_duration_seconds_count{operation="S3.GetObject"/"S3.PutObject",status_code="200"}` has data | Either enable `loki.storage.use_thanos_objstore: true`, or point the dashboard at `loki_s3_request_duration_seconds_*`; gate the dashboard on the setting |

## 6. Configuration facts behind "expected" empties

* Loki pods have **no** resource requests/limits (`kubectl get deploy … -o jsonpath='{.spec.template.spec.containers[*].resources}'` → `{}`), so `kube_pod_container_resource_requests` exists only for `container="memcached"`. Request/limit panels would be empty even with the right metric name until values are set.
* There are **no PVCs** in the cluster (no `kubelet_volume_stats_*` series at all), which makes *Disk Space Utilization* panels empty everywhere.
* `loki_discarded_samples_total` has no children because no discard event has occurred (the `fake` tenant pushed valid lines only).
* `loki_objstore_bucket_last_successful_upload_time` is 0 while `loki_s3_request_duration_seconds_count` shows real PUT/GET — consistent with the legacy S3 client being used, not the Thanos bucket client.
* All 26 `app_instance`-only empties were re-run without the matcher and returned series (e.g. 12 pods for `Loki / Logs | cpu`, 1 for `Reads Resources | CPU`), proving the selector is the only blocker.

## 7. Open questions / data needed

1. **`loki_objstore_bucket_*` with the legacy S3 client** — *unconfirmed* whether the Thanos object-store operation series are expected to appear when `use_thanos_objstore=false`. Code path says no (`factory.NewObjectClient` only wraps with `bucket.NewObjectClient` when `UseThanosObjstore`), and only the startup gauge exists. Data that would settle it: an upstream changelog/PR or a reference deployment with `use_thanos_objstore: true` showing the series. Affected: all 21 queries of *Loki / Object Store Thanos*.
2. **`loki_cell:bytes:rate1m`** — the rule is referenced by *Bloom Build → Required CPUs to not lag behind* but is absent from the chart's `loki_rules.yaml` and from the v3.7.11 mixin sources in the clone. *Unconfirmed* whether it is supposed to be shipped by the mixin/operator or must be defined by the user. Data needed: the upstream mixin release/commit that introduces the rule. Affected: 1 panel (refs A,C are additionally blocked by bloom metrics/`app_instance`).
3. **Bloom dashboards** — *unconfirmed* whether they are intentionally always shipped (no `enabled` condition in `templates/monitoring/dashboards/`). Data needed: chart maintainers' intent / issue. Affected: ~106 bloom queries; the fix could be a values gate.
4. **`container_spec_*`** — the panels assume these kubelet metrics are kept, but a **default** kube-prometheus-stack drops them (`regex: container_spec.*`). *Unconfirmed* whether the upstream mixin intends a non-default kps setting. Data needed: kps/kubelet ServiceMonitor documentation for enabling `container_spec_*`. Affected: 26 queries (all `CPU`/`Memory` limit sub-panels in the Resources/Retention/Bloom dashboards).
5. **BoltDB rows in Reads/Writes and Operational** — *unconfirmed* whether the dashboards are expected to be used with both `boltdb-shipper` and `tsdb` schemas (rows are per-index-type and not gated). Data needed: mixin docs/changelog; currently 14 queries are dead on schema v13.
6. **`loki_distributor_ingester_append_failures_total`** — *unconfirmed* whether it was intentionally removed without a dashboard update (no deprecation shim found in `pkg/distributor`). Data needed: upstream changelog entry. Affected: 1 panel.
7. **Duplicate `job=""` matcher in *Latency Planner*** — present in the upstream mixin too (not only in the chart); *unconfirmed* if it is a known upstream bug. Affected: 1 target (ref F of the S3 variant).
8. **Retention/deletion dashboards** — *unconfirmed* whether the chart should enable retention or gate the dashboards; no default is set anywhere in `values.yaml`. Data needed: maintainers' intent. Affected: 21 queries (15 retention + 6 deletion).
9. **Ruler "Recording Rules" dashboard** — *unconfirmed* whether it is meant for `ruler.remote_write` users only (the metrics are strictly WAL/remote-write). Data needed: mixin documentation. Affected: 7 queries.
10. **Promtail panel** — *unconfirmed* whether shipping a Promtail dashboard in a chart that does not deploy Promtail is intentional. Affected: 1 query.
