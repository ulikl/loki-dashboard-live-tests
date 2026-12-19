# Loki Helm chart dashboards — verification report

**Chart:** deployed `grafana-community/loki` **22.0.2** (appVersion **3.7.11**, revision 1; local checkout `helm-charts/charts/
loki` is 22.0.1 — the live 22.0.2 dashboard ConfigMaps were extracted for template inspection)
**Mode:** **Distributed** (k3d, `namespace=loki`)
**Storage:** SeaweedFS S3 (`http://seaweedfs.loki-storage.svc.cluster.local:8333`), schema **v13 / TSDB**, `auth_enabled: false
`, RF=1
**Enabled in current values:** Bloom Build (planner + builder) and Bloom Gateway (`loki.bloom_build.enabled=true`, `loki.bloom_
gateway.enabled=true`, `bloom_creation_enabled=true`, `bloom_gateway_enable_filtering=true`), PVCs (ingester, index-gateway, co
mpactor, ruler, bloom-planner, bloom-gateway), compactor retention + deletion (`retention_enabled=true`, `delete_request_store=
s3`, `retention_period=168h`, `apply_interval=15m`), ruler rules with remote-write to kube-prometheus-stack, and Loki container
 requests/limits (`requests: cpu 50m / memory 128Mi`, `limits: cpu 1 / memory 1Gi`).
**Components running:** canary, chunks-cache, compactor, distributor, gateway (nginx), index-gateway, ingester, querier, query-
frontend, query-scheduler, results-cache, ruler, bloom-builder, bloom-gateway, bloom-planner
**Not deployed:** pattern-ingester, dataobj/logline extras, overrides exporter, promtail

## 1. Method

* Source of results: `results-Distributed.json` — 545 queries over 13 dashboards, produced after `push_sample_logs.py`.
* Classification: **OK** = `series > 0` (277); **MISS** = empty result with diagnosis `metric not found unfiltered` (169); **EM
PTY** = all metrics exist unfiltered, but filters/labels/values exclude them (95); **ERROR** = non-empty query/datasource error
 (4).
* JSON `MISS` means the metric/series was absent **at check time**. Later live checks showed several activity-dependent series
had appeared (for example compactor retention marker/apply metrics and bloom store fetch-size histograms); this report records
the JSON status and notes the live recoverability.
* Every non-OK query was investigated against the live cluster, Prometheus (via the Grafana proxy/Kubernetes API proxy), direct
 Loki pod `/metrics` snapshots, kube-state-metrics, and the Loki v3.7.11 / chart source. No web search or fetch was used. The H
elm chart and values were not modified.
* Datasource audit: Grafana has `Prometheus` (`uid=prometheus`, default), `Loki` (`uid=loki`) and `Alertmanager` (`uid=alertman
ager`); there is no datasource with uid `000000134`.

## 2. Summary

| Dashboard | queries | OK | MISS | EMPTY | ERROR |
|---|---:|---:|---:|---:|---:|
| Loki / Bloom Build | 107 | 37 | 24 | 46 | 0 |
| Loki / Bloom Gateway | 86 | 24 | 29 | 29 | **4** |
| Loki / Chunks | 24 | **24** | 0 | 0 | 0 |
| Loki / Deletion | 12 | 8 | 4 | 0 | 0 |
| Loki / Logs | 10 | 7 | 2 | 1 | 0 |
| Loki / Object Store Thanos | 21 | 0 | 21 | 0 | 0 |
| Loki / Operational | 105 | 57 | 46 | 2 | 0 |
| Loki / Reads | 40 | 30 | 5 | 5 | 0 |
| Loki / Reads Resources | 59 | 38 | 14 | 7 | 0 |
| Loki / Recording Rules | 7 | 5 | 0 | 2 | 0 |
| Loki / Retention | 29 | 13 | 15 | 1 | 0 |
| Loki / Writes | 27 | 22 | 5 | 0 | 0 |
| Loki / Writes Resources | 18 | 12 | 4 | 2 | 0 |
| **Total** | **545** | **277** | **169** | **95** | **4** |

### Root-cause distribution of the 268 non-OK queries

**MISS (169)**

| Cause | MISS | Dashboards |
|---|---:|---|
| Storage-backend metrics for backends not configured (GCS, Azure Blob, Consul, Bigtable, DynamoDB; deployment uses S3) | 63 | Bloom Build 16, Bloom Gateway 8, Operational 39 |
| Lazily-created/activity-dependent bloom, retention or deletion metric children absent at check time | 36 | Bloom Build 1, Bloom Gateway 18, Deletion 4, Retention 13 |
| `container_spec_*` dropped by the default kube-prometheus-stack kubelet `metricRelabelings` (`regex: container_spec.*`) | 26| Bloom Build 4, Bloom Gateway 2, Reads Resources 14, Retention 2, Writes Resources 4 |
| Thanos object-store operation metrics not emitted because `use_thanos_objstore=false` (legacy S3 client is active) | 21 | Object Store Thanos |
| BoltDB-shipper request metrics not emitted because index schema is TSDB v13 (`loki_tsdb_shipper_*` exists) | 14 | Operational 4, Reads 5, Writes 5 |
| `kube_pod_container_status_last_terminated_reason` exposed by kube-state-metrics but has no samples (no container has terminated/restarted) | 4 | Bloom Build 2, Bloom Gateway 1, Logs 1 |
| `loki_discarded_samples_total` is a `CounterVec` with no label children (no discard events) | 2 | Operational |
| `loki_distributor_ingester_append_failures_total` removed in Loki 3.7.11 (replacement: `..._append_timeouts_total`) | 1 | Operational |
| Missing recording rule `loki_cell:bytes:rate1m` | 1 | Bloom Build |
| Promtail not deployed (`promtail_custom_bad_words_total`) | 1 | Logs |
| **Total** | **169** | |

**EMPTY (95)**

| Cause | EMPTY | Dashboards |
|---|---:|---|
| Bloom/index-gateway job selector mismatch: dashboards query `$namespace/bloom-*` and `$namespace/index-gateway`, but the ServiceMonitor creates `loki/loki-bloom-*` and `loki/loki-index-gateway` | 60 | Bloom Build 44, Bloom Gateway 16 |
| No `/logproto.BloomGateway/FilterChunkRefs` route/series or traffic (job regex matches the live job) | 11 | Bloom Gateway 6, Reads 5 |
| Disk join on `instance` fails: node-exporter is `172.18.0.2:9100`, cAdvisor/kubelet is `172.18.0.2:10250`; device names also differ (`vda` vs `/dev/vdc`) | 12 | Bloom Gateway 4, Reads Resources 6, Writes Resources 2 |
| Zero/healthy-value filters exclude healthy samples (`== 0`, `> 0`, `> 0` old timestamp, zero-activity ratio) | 4 | Recording Rules 2, Retention 1, Operational 1 |
| No container restarts in the window (`increase(kube_pod_container_status_restarts_total[10m]) > 0`) | 3 | Bloom Build 2, Operational 1 |
| Wrong label/metric: `statefulset="bloom-gateway"` instead of `loki-bloom-gateway`; bloom cache queried with `loki_embeddedcache_*{cache="bloom-blocks-cache"}` instead of `loki_bloom_blocks_cache_*` | 3 | Bloom Gateway 3 |
| No querier PVC (only PVCs exist for ingester, index-gateway, compactor, ruler, bloom-planner, bloom-gateway) | 1 | Reads Resources |
| Logs `tx` selects `container=~"$container"` on `container_network_transmit_bytes_total`, which has no `container` label (only `pod`, `interface`, `job=kubelet`) | 1 | Logs |
| **Total** | **95** | |

**ERROR (4):** all four are in `Loki / Bloom Gateway` and fail with `Data source not found: uid='000000134'` because those targets hardcode a datasource uid that is not configured in Grafana.

Key live observations behind the classifications:

* Bloom planner and builder are running and exposing metrics under `job="loki/loki-bloom-planner"` and `job="loki/loki-bloom-builder"`: planner planned/completed tasks are 510 (success), connected builders is 1, and builder series/bytes-per-task histograms have samples. The many Bloom Build EMPTY panels are therefore not “bloom not deployed”; they are primarily the job-name mismatch (plus zero-value/activity conditions on a few panels).
* Bloom Gateway exposes metrics under `job="loki/loki-bloom-gateway"`, but its request metrics have only `metrics`, `ready`, `l
oki_api_v1_status_buildinfo` and `config` routes — no `FilterChunkRefs` route series. `loki_bloom_gateway_filtered_*`/`requested_*` sums exist with value 0; `loki_bloom_gateway_querier_*` exists on `loki/loki-index-gateway`; `loki_index_gateway_prefilter_chunks_sum{route="chunk_refs"}` exists with value 210. Worker/queue and cache-eviction metric vectors have no label children until tasks/queries/evictions occur.
* Compactor retention is enabled. `loki_compactor_apply_retention_operation_total{status="success"}=5`, `loki_compactor_load_pending_requests_attempts_total{status="success"}=6`, and `loki_boltdb_shipper_retention_marker_{count,table_processed}_total` plus marker-table processed duration histograms exist live (they were MISS at JSON check time). `loki_boltdb_shipper_retention_sw
eeper_chunk_deleted_duration_seconds_*` is still absent pending expired-chunk deletion by the sweeper.
* Ruler WAL metrics exist: `loki_ruler_wal_appender_ready{tenant="fake"}=1`, `loki_ruler_wal_prometheus_remote_storage_samples_
pending{tenant="fake", remote_name="fake-rw-kps"}=0`. The two EMPTY Recording Rules panels are healthy-zero panels.

## 3. Data-path, relabeling and remote-write audit

| Check | Result |
|---|---|
| Loki ServiceMonitor | `relabelings` only: `job: loki/$1` and `app_instance: loki`; **no `metricRelabelings`**. This is why live jobs are `loki/loki-bloom-planner`, `loki/loki-bloom-builder`, `loki/loki-bloom-gateway`, `loki/loki-index-gateway`, `loki/l
oki-querier`, etc. |
| All ServiceMonitor/PodMonitor `metricRelabelings` | kube-prometheus-stack defaults; the kubelet ServiceMonitor contains a default `action: drop`, `regex: container_spec.*` on `__name__`. No rule matches or drops `loki_*`. |
| Prometheus `remoteWrite` | none configured on the Prometheus CR (no `writeRelabelConfigs` to drop/mutate series) |
| Effective Prometheus config | no drop rule for `loki_*`; only kubelet/cAdvisor defaults including `container_spec.*` |
| Missing metrics vs Loki pod `/metrics` | Union of direct snapshots had 833 metric names. The MISS metrics were absent at the JSON check time; subsequent live snapshots showed some had appeared after activity/retention (`loki_compactor_apply_retention_operation_total`, retention marker metrics, `loki_bloom_store_*_fetched_size_bytes_bucket`, etc.), while the rest are still absent, lazily-created children not yet exercised, or stale/unconfigured metric names. **No `loki_*` metric was lost via relabeling or remote-write.** |
| `kube_pod_container_status_last_terminated_reason` | Direct kube-state-metrics `/metrics` exposes `# HELP`/`# TYPE`, but has no samples because no container has terminated. It is not dropped by relabeling; `kube_pod_container_status_restarts_total` is present with value 0 for all Loki containers. |
| Grafana datasources | `prometheus` (default), `loki`, `alertmanager`; no `000000134`. |

## 4. Chart and dashboard defects

These are defects in the dashboards or their assumptions, not missing data loss on the Prometheus path:

1. **Bloom job-name mismatch in dashboard selectors.** `loki-dashboards-loki-bloom-build.json` uses `job="$namespace/bloom-planner"` / `job="$namespace/bloom-builder"`, and `loki-dashboards-loki-bloom-gateway.json` uses `job="$namespace/bloom-gateway"` /
 `job="$namespace/index-gateway"`. The ServiceMonitor produces `loki/loki-bloom-planner`, `loki/loki-bloom-builder`, `loki/loki-bloom-gateway`, and `loki/loki-index-gateway`. This alone excludes **60** EMPTY queries. Some Bloom Gateway regex selectors (`job=~"(loki)/.*-bloom-gateway"`) do match, which isolates the separate no-route/no-traffic cause for those panels.
2. **Hardcoded datasource uid `000000134`.** Bloom Gateway panels **97** (`Found/Skipped/Missing chunks`, ref A), **98** (`Filtered chunks`, ref B), **107** (`Found/Skipped/Missing series`, ref A) and **108** (`Filtered series`, ref B) use `uid: "000000134"` instead of `${datasource}`. Five occurrences exist in the dashboard (one hidden target), producing the 4 ERROR queries.
3. **Wrong StatefulSet label.** Bloom Gateway `Readiness` panel **72** refs B/D query `statefulset="bloom-gateway"`; the live StatefulSet is `loki-bloom-gateway`, so both queries are EMPTY.
4. **Duplicate `job` matcher.** Bloom Build panel **69** ref F (`Latency Planner`, S3 target) contains `{app_instance="loki", job="$namespace/bloom-planner", job=""}`. A selector with two different values for `job` can never match, even after the job-name mismatch is fixed.
5. **`Disk Reads` panels multiply the writes metric.** `loki-dashboards-loki-reads-resources.json` panels **11** (Querier), **17** (Index Gateway) and **23** (Bloom Gateway) query `container_fs_writes_bytes_total` inside `Disk Reads`; `loki-dashboards-loki-writes-resources.json` panel **9** (Ingester) has the same bug. Bloom Gateway’s own panel **84** ref D correctly uses `container_fs_reads_bytes_total`, while panels 85/102 use the matching write/read metrics.
6. **Disk joins use incompatible `instance` labels.** Node-exporter series use `instance="172.18.0.2:9100"` and devices `vda/vdb/vdc`; cAdvisor `container_fs_*` series use `instance="172.18.0.2:10250"` and devices `/dev/vdc`. Joins on `instance` therefore return empty for Bloom Gateway, Reads Resources and Writes Resources disk panels.
7. **Bloom cache panel uses the wrong metric family.** Bloom Gateway panel **76** ref A (`Average item size`) and panel **20**ref A (`Cache size (per pod)`) query `loki_embeddedcache_memory_bytes`/`loki_embeddedcache_entries` with `cache="bloom-blocks-cache"`. Live embedded-cache series only exist for the ingester; Bloom Gateway exposes `loki_bloom_blocks_cache_*` (entries, usage bytes, added/fetched/evicted). `Average item size` ref A is EMPTY.
8. **Unshipped recording rule.** Bloom Build `Required CPUs to not lag behind` ref B queries `loki_cell:bytes:rate1m`, which is not present in the chart’s `loki_rules.yaml`, the live PrometheusRule/recording rules, or the v3.7.11 mixin sources available locally.
9. **Schema-unaware BoltDB rows.** The `BoltDB Index` rows in Reads and Writes, plus Operational `Latency By Operation`/`Status By Method`, query `loki_boltdb_shipper_request_duration_seconds_*`; this deployment uses schema v13/TSDB, which exposes `loki_tsdb_shipper_*` instead. These rows are not gated by schema.
10. **Promtail-dependent Logs panel.** Logs `bad words` queries `promtail_custom_bad_words_total`, but this chart does not deploy Promtail.
11. **Logs `tx` selects a nonexistent label.** `container_network_transmit_bytes_total` has no `container` label, so `{container=~"$container"}` excludes all 12 pod/interface series; `rx` works because it does not apply that selector.
12. **Multi-backend panels carry inactive backend targets.** Bloom Build/Bloom Gateway/Operational panels include GCS, Azure Blob, Bigtable, DynamoDB and Consul metric families although this install uses S3 only (63 MISS queries). The Thanos Object Store dashboard is likewise shipped while `use_thanos_objstore=false` (21 MISS), and the Object Store dashboard is not gated on that value.
13. **Mislabelled builder panel.** Bloom Build panel **128** is titled `Latency Planner` but all its targets use `job="$namespace/bloom-builder"` (inherited mixin naming defect); those targets are additionally MISS because they query GCS metrics.

## 5. Problems per dashboard

Legend: **MISS** = referenced metric/family absent at check time; **EMPTY** = metric exists but selector/values exclude all series; *unconfirmed* = not provable from cluster/source.

### Loki / Bloom Build — 37 OK / 24 MISS / 46 EMPTY

| Panel (refIds) | Status | Cause | Suggested fix |
|---|---|---|---|
| Job-mismatched metric panels (44 queries): Overall progress (D), Progress by tenant (D), Tasks (A–D), Tasks per builder (A,C,D), Series per task (A–D), Bytes per task (A–C), Tasks per tenant (A–C), Tokens rate (B,C), tokens/s by collision type (B), Bloom size (D–F), Chunks indexed (B), Created/Deleted Metas, Created/Deleted Blocks, Blocks reused, Running now?, Retention running, MB/s per core (B), S3 QPS/Latency Planner & Builder targets | EMPTY | Dashboards query `job="loki/bloom-planner"` / `job="loki/bloom-builder"`; actual jobs are `loki/loki-bloom-planner` / `loki/loki-bloom-builder`. Live planner/builder metrics have data (planned/completed tasks 510, connected builders 1, task histograms populated). Running/Retention running are also 0. | Update selectors to the actual `loki/loki-bloom-*` job names (or align ServiceMonitor job relabeling); keep value/activity conditions in mind for “Running now?” |
| Container restarts (A, builder and planner) | EMPTY | `increase(kube_pod_container_status_restarts_total[10m]) > 0`; all containers have 0 restarts | Expected; keep `> 0` for event-only display |
| Memory (workingset) (C) and Memory per pod (workingset) (C), builder + planner (4) | MISS | `container_spec_memory_limit_byte
s` dropped by kube-prometheus-stack kubelet `metricRelabelings` (`regex: container_spec.*`) | Use `kube_pod_container_resource_
limits{resource="memory"}` (limits are now set) or retain `container_spec_*` in kps values |
| Container restarts reason per pod (A, builder + planner) | MISS | `kube_pod_container_status_last_terminated_reason` is expos
ed with HELP/TYPE but has no series because no container terminated | Expected until a restart/termination; panel will work once a termination occurs (no relabeling issue) |
| QPS Planner (B), Latency Planner (D–F), QPS Builder (B), Latency Builder (D–F) — GCS/Azure targets (16) | MISS | `loki_gcs_request_duration_seconds_*` and `loki_azure_blob_request_duration_seconds_*` do not exist; backend is S3. Includes panel 128 titled “Latency Planner” but using builder job | Hide backend-specific targets or template by configured backend; fix panel 128’s job/title |
| Required CPUs to not lag behind (B) | MISS | Recording rule `loki_cell:bytes:rate1m` is absent from chart and live Prometheus | Define/ship the recording rule or replace the panel query; verify intended upstream source |
| Retention time (A) | MISS | `loki_bloomplanner_retention_time_seconds_bucket` is a lazy `HistogramVec` label child; no bloom retention run has completed (`loki_bloomplanner_retention_running=0`) | Expected until planner bloom retention runs; confirm intended bloom retention settings, or show zero/empty state explicitly |
| Latency Planner panel 69 ref F | EMPTY | Duplicate `job="$namespace/bloom-planner", job=""` matcher, in addition to job mismatch/backend selector (§4.4) | Remove empty `job=""` matcher and use actual job |

### Loki / Bloom Gateway — 24 OK / 29 MISS / 29 EMPTY / 4 ERROR

| Panel (refIds) | Status | Cause | Suggested fix |
|---|---|---|---|
| Found/Skipped/Missing chunks (A), Filtered chunks (B), Found/Skipped/Missing series (A), Filtered series (B) | **ERROR** (4)
| Hardcoded datasource uid `000000134`; Grafana only has `prometheus`/`loki` | Replace with `${datasource}` |
| QPS (A), Latency (A–C) — GCS/Azure targets (8) | MISS | `loki_gcs_request_duration_seconds_*` and `loki_azure_blob_request_duration_seconds_*` absent; backend is S3 | Hide non-S3 targets or select backend from values |
| Memory (workingset) (C), Memory (heap inuse) (C) | MISS | `container_spec_memory_limit_bytes` dropped by kps kubelet default relabeling | Use `kube_pod_container_resource_limits{resource="memory"}` |
| Container restarts (C) | MISS | `kube_pod_container_status_last_terminated_reason` has no samples (no terminations) | Expected until termination; not a scrape/relabel loss |
| Block query latency (A–C), Queue Latency (A–C), Queue Size (B), Processing time for tasks (A–C), Tasks dequeued/processed (A,B), Worker Iterations per second (A), Dequeue duration (A), Dequeue count (B) — 15 queries | MISS | Bloom Gateway queue/worker metrics are `Vec`/histogram children created only when a task/query is processed. No `FilterChunkRefs` traffic has reached the gateway; `worker.go` blocks on dequeue and no task children exist | Expected until real bloom filtering traffic; verify bloom gateway is used by queries and generate traffic, or show idle state |
| Cache rate (F) | MISS | `loki_bloom_blocks_cache_evicted_total` is a lazy `CounterVec` child; cache entries = 0 and no eviction has occurred | Expected until eviction; exercise cache capacity/eviction |
| Bloom Store (C,D) | MISS | `loki_bloom_store_{blocks,metas}_fetched_size_bytes_bucket` were absent at check time; they appeared live later (11 bucket series each) | Re-run after activity; dashboard could show “no fetch yet” rather than missing |
| Filter ratio - Bloom Gateway (server) (A,B), Filter ratio (gateway range A,B), Filter ratio - Index Gateway (client) (A,B), Filter ratio (index range A,B), Filter ratio - Index Gateway by route (A), Data skipped (A,B), S3 QPS (A)/Latency (A–C), QPS route selector (B) — 16 queries | EMPTY | Job selector mismatch: `loki/bloom-gateway` vs actual `loki/loki-bloom-gateway`, and `loki/index-gateway` vs actual `loki/loki-index-gateway`. `loki_index_gateway_prefilter_chunks_sum{route="chunk_refs"}` exists with value 210, but the query filters wrong job; filter sums/querier counters are 0 with no filtering traffic. QPS route ref B also targets a route that has no series. | Change jobs to actual `loki/loki-bloom-gateway` / `loki/loki-index-gateway`; panels still need bloom-query traffic/values to show meaningful ratios |
| QPS per Pod (B), Latency recording-rule targets (A–D, 4), Per Pod Latency (B) — 6 queries | EMPTY | Job regex `(loki)/.*-bloom-gateway` matches the live job, but there is no `loki_request_duration_seconds_count` series for `/logproto.BloomGateway/FilterChunkRefs` and no corresponding `cluster_job_route` recording-rule route. Gateway only exposes `metrics`, `ready`, `loki_api_v1_status_buildinfo`, `config` routes | Send real FilterChunkRefs queries through Bloom Gateway; keep panels empty/idle-state until traffic exists |
| Readiness (B,D) | EMPTY | Query uses `statefulset="bloom-gateway"`; actual StatefulSet is `loki-bloom-gateway` | Fix statefulset label |
| Disk reads (D), Disk writes (D), Disk reads/writes (D,A) — 4 | EMPTY | Node-exporter/cAdvisor `instance` port mismatch (`:9100` vs `:10250`) and device naming mismatch; joins return empty | Join on pod/node or normalize `instance`/device (e.g. `label_replace` strip port); use `container_fs_*` where appropriate |
| Average item size (A) | EMPTY | Queries `loki_embeddedcache_memory_bytes`/`entries{cache="bloom-blocks-cache"}`; only ingester has embedded-cache series. Bloom Gateway exposes `loki_bloom_blocks_cache_*` | Use `loki_bloom_blocks_cache_usage_bytes / lok
i_bloom_blocks_cache_entries` (ref B already does this) |

### Loki / Chunks — 24 OK

No non-OK queries. All `loki_chunk_store_*` and `loki_ingester_chunks_*` panels return data.

### Loki / Deletion — 8 OK / 4 MISS

| Panel (refIds) | Status | Cause | Suggested fix |
|---|---|---|---|
| Delete Requests Received / Day (A), Delete Requests Processed / Day (A), Failures in Loading Delete Requests / Hour (A), Lines Deleted / Sec (A) | MISS | Deletion is configured (`retention_enabled=true`, `delete_request_store=s3`), but these compactor delete-request counters/histograms are created/updated only by delete-request activity. No delete request has produced these series yet. Live check now shows `loki_compactor_load_pending_requests_attempts_total{status="success"}=6`; the panel queries `status="fail"`, and received/processed/deleted-lines remain absent | Submit/process a real delete request to populate; make panels display 0 when no delete traffic exists (`or vector(0)`) and query `status="fail"` only if failure tracking is intended |

### Loki / Logs — 7 OK / 2 MISS / 1 EMPTY

| Panel (refIds) | Status | Cause | Suggested fix |
|---|---|---|---|
| bad words (A) | MISS | `promtail_custom_bad_words_total` absent because Promtail is not deployed by this chart | Remove/gatepanel or document that Promtail is a separate installation |
| restarts (A) | MISS | `kube_pod_container_status_last_terminated_reason` has no series because no container has terminated |
Expected until a restart; alternatively query `increase(kube_pod_container_status_restarts_total[30m]) > 0` |
| tx (A) | EMPTY | `container_network_transmit_bytes_total` has no `container` label, so `{container=~"$container"}` excludes all series. (`rx` works because it does not filter on `container`.) | Aggregate by `pod` without the `container` matcher, or join pod metadata before filtering |

### Loki / Object Store Thanos — 0 OK / 21 MISS

| Panel (refIds) | Status | Cause | Suggested fix |
|---|---|---|---|
| RPS / operation (A), Error rate / operation (A), Transport error rate / method and status code (A), Op: Get/GetRange/Exists/Attributes/Upload/Delete (each A–C) — 21 queries | MISS | `loki.storage.use_thanos_objstore=false`. Thanos object-store operation counters/histograms (`loki_objstore_bucket_operations_total`, `..._operation_duration_seconds_*`, failures, transport) are not emitted; only `loki_objstore_bucket_last_successful_upload_time` exists (value 0). Real S3 traffic uses legacy `loki_s3_request_duration_seconds_*` | Gate/hide this dashboard when `use_thanos_objstore=false`, or point panels at `loki_s3_*`; enabling Thanos object store would emit these metrics but replaces the S3 client whose metrics other dashboards use |

### Loki / Operational — 57 OK / 46 MISS / 2 EMPTY

| Panel (refIds) | Status | Cause | Suggested fix |
|---|---|---|---|
| Non-S3 storage backend panels (39): Consumed Capacity Rate (A), Dropped Rate (A), Failure Rate (A), Throttled Rate (A), Query Pages (A–C) [DynamoDB]; GetTable/ListTables/MutateRows/ReadRows Latency (A–C) and Status (A) [Bigtable]; Latency By Operation (A–C for Consul/GCS/DynamoDB/Azure targets) and Status By Method/Status By Operation cloud targets — 39 queries | MISS | `loki_dynamo_*`, `loki_bigtable_*`, `loki_gcs_*`, `loki_azure_blob_*` and `loki_consul_*` metrics do not exist because only S3 is configured | Hide backend-specific rows/targets and template by configured storage backend |
| Latency By Operation (A–C), Status By Method (A) — BoltDB targets (4) | MISS | `loki_boltdb_shipper_request_duration_seconds_*` absent; index schema is TSDB v13 and `loki_tsdb_shipper_*` exists | Use TSDB-shipper metrics for this schema or hide the BoltDB block |
| Discarded Lines (A), Discarded Lines Per Interval (A) | MISS | `loki_discarded_samples_total` is a `CounterVec` with no label children because no sample has been discarded | Expected on idle/valid load; add `or vector(0)` or show no-discard state |
| Append Failures By Ingester (A) | MISS | `loki_distributor_ingester_append_failures_total` was removed in Loki 3.7.11; current metrics include `loki_distributor_ingester_appends_total` and `loki_distributor_ingester_append_timeouts_total` | Replace with `rate(loki_distributor_ingester_append_timeouts_total[...])` or remove the panel |
| Container Restarts (B) | EMPTY | `increase(kube_pod_container_status_restarts_total{namespace="loki"}[10m]) > 0`; all 18 Loki container series are 0 restarts | Expected; event-only panel |
| Chunks Flushed/Sec (B) | EMPTY | Ratio of `increase(deduped_chunks_total)` / `increase(ingester_chunks_flushed_total)` over `$__rate_interval`. `loki_chunk_store_deduped_chunks_total` is 0 and the flushed/deduped window had no qualifying increase at check time; current live values show flushed increase ≈1.01 and deduped increase 0 (ratio 0), so the panel is zero/activity-dependent | Expected for the synthetic load; ensure zero is displayed rather than “No data” (e.g. `... or vector(0)`) |

### Loki / Reads — 30 OK / 5 MISS / 5 EMPTY

| Row / panel (refIds) | Status | Cause | Suggested fix |
|---|---|---|---|
| **Bloom Gateway** row: QPS (A), Latency (A–C), Per Pod Latency (A) — 5 | EMPTY | `job=~"(loki)/(.*-bloom-gateway\|.*-backend\|loki)"` matches `loki/loki-bloom-gateway`, but the route filter selects `FilterChunkRefs`/Index Gateway routes that have no series (no Bloom Gateway `FilterChunkRefs` traffic) | Send real query traffic through Bloom Gateway; gate/hide row while trafficis zero |
| **BoltDB Index** row: QPS (A), Latency (A–C), Per Pod Latency (A) — 5 | MISS | `loki_boltdb_shipper_request_duration_seconds_*` absent with TSDB schema; TSDB Index row uses `loki_tsdb_shipper_*` and is OK | Hide BoltDB row for schema v13/TSDB or point to TSDB metrics |

All other rows (Frontend, Querier, Ingester, Ingester–Zone Aware, Index Gateway, TSDB Index) are OK.

### Loki / Reads Resources — 38 OK / 14 MISS / 7 EMPTY

Rows: Query Frontend, Query Scheduler, Querier, Index Gateway, Bloom Gateway, Ingester, Ruler.

| Panels (refIds) | Status | Cause | Suggested fix |
|---|---|---|---|
| `CPU` (container_spec CPU quota/period) and `Memory (workingset)` (container_spec memory limit) — 2 queries in each of 7 rows (14) | MISS | `container_spec_cpu_quota`, `container_spec_cpu_period`, `container_spec_memory_limit_bytes` are dropped by the kubelet ServiceMonitor default `metricRelabelings` (`regex: container_spec.*`) | Use `kube_pod_container_resource_limits{resource="cpu"\|"memory"}` (limits are configured for all Loki components) |
| `Disk Writes` (A) and `Disk Reads` (A) in Querier, Index Gateway and Bloom Gateway rows (6) | EMPTY | Node-exporter/cAdvisor `instance` ports and device labels differ, so the `instance` join is empty. In addition, all three `Disk Reads` panels query `container_fs_writes_bytes_total` instead of reads (chart bug) | Fix join label normalization (`instance` port / `pod` / device) and change reads to `container_fs_reads_bytes_total` |
| `Disk Space Utilization` (A) — Querier row (1) | EMPTY | No querier PVC exists, so `kubelet_volume_stats_*{persistentvolumeclaim=~".*querier.*"}` has no series | Add a querier PVC if storage utilization is wanted, or hide the panel for components without PVCs |

Other resource panels (`CPU` usage, `Memory` requests/working set, and Disk Space Utilization for rows with PVCs) are OK.

### Loki / Recording Rules — 5 OK / 2 EMPTY

| Panel (refIds) | Status | Cause | Suggested fix |
|---|---|---|---|
| Appenders Not Ready (A) | EMPTY | Query `sum(loki_ruler_wal_appender_ready) by (pod, tenant) == 0`; live series is `1` (ready), so healthy value is excluded | Expected healthy state; optionally show value with threshold coloring instead of filtering to
 `== 0` |
| Pending Samples (A) | EMPTY | Query `max(loki_ruler_wal_prometheus_remote_storage_samples_pending{tenant=~".*"}) by (tenant,pod) > 0`; live value is `0`, so no pending samples | Expected healthy state |

The other 5 Recording Rules panels are OK; ruler remote-write/WAL metrics exist under the live ruler.

### Loki / Retention — 13 OK / 15 MISS / 1 EMPTY

| Panels (refIds) | Status | Cause | Suggested fix | 
|---|---|---|---|
| `CPU` (A), `Memory (workingset)` (A) — container_spec targets (2) | MISS | `container_spec_cpu_*` / `container_spec_memory_limit_bytes` dropped by kps kubelet default relabeling | Use `kube_pod_container_resource_limits` |
| Mark Operations Per Status (A), Processed Tables Per Action (A), Modified Tables (A), Marks Creation Rate Per Table (A), Marked Chunks (24h) (A), Mark Table Latency (A–C), Delete Chunks (24h) (A), Delete Latency (A–C), Delete Rate Per Status (A) — 13 | MISS | Retention is enabled, but these are lazy/runtime-populated metric children/histograms. At check time no retention run had populated them. Live checks now show `loki_compactor_apply_retention_operation_total{status="success"}=5`, `loki_boltdb_shipper_retention_marker_count_total`, `..._marker_table_processed_total` and marker-table duration histograms. The `loki_boltdb_shipper_retention_sweeper_chunk_deleted_duration_seconds_*` family (Delete Chunks/Delete Latency/Delete Rate) is still absent pending actual expired-chunk deletion by the sweeper | Re-run after retention/sweeper cycles; for dashboards, show idle state or `or vector(0)` until first run/deletion; investigate why sweeper has not deleted expired chunks if it should have by now |
| Sweeper Lag (A) | EMPTY | `loki_boltdb_shipper_retention_sweeper_marker_file_processing_current_time` exists on the compactor with value 0, but the query filters `> 0`; `time() - (...)` therefore has no input | Treat 0 as “no marker processed yet” or remove `> 0`/handle zero explicitly |

### Loki / Writes — 22 OK / 5 MISS

| Row / panel (refIds) | Status | Cause | Suggested fix |
|---|---|---|---|
| **BoltDB Index** row: QPS (A), Latency (A–C), Per Pod Latency (A) — 5 | MISS | Same BoltDB-vs-TSDB mismatch: `loki_boltdb_shipper_request_duration_seconds_*` absent with schema v13/TSDB | Hide BoltDB row or use `loki_tsdb_shipper_*` |

All other rows (Distributor, Distributor–Structured Metadata, Ingester, Ingester–Zone Aware, Index) are OK.

### Loki / Writes Resources — 12 OK / 4 MISS / 2 EMPTY

Rows: Distributor, Ingester.

| Panels (refIds) | Status | Cause | Suggested fix |
|---|---|---|---|
| `CPU` (container_spec quota/period) and `Memory (workingset)` (container_spec memory limit) in both rows (4) | MISS | `container_spec_*` dropped by kube-prometheus-stack kubelet `metricRelabelings` | Use `kube_pod_container_resource_limits{resource="cpu"\|"memory"}` |
| `Disk Writes` (A), `Disk Reads` (A) — Ingester row (2) | EMPTY | Node-exporter/cAdvisor `instance` port/device mismatch; `Disk Reads` also incorrectly queries `container_fs_writes_bytes_total` (chart bug) | Fix join labels and reads metric |

Ingester `Disk Space Utilization` is OK because the ingester PVC exists; the remaining resource panels are OK.

## 6. Configuration and source evidence for expected empties

* **Resource limits/requests are now set** on all Loki app containers (`requests 50m/128Mi`, `limits 1 CPU/1Gi`), so `kube_pod_container_resource_requests` and `..._limits` exist in Prometheus. The remaining resource-panel MISS queries are specifically for `container_spec_*` (kubelet cadvisor metric dropped by kps), not missing requests/limits.
* **PVCs exist** for ingester, index-gateway, compactor, ruler, bloom-planner and bloom-gateway. Only the Querier `Disk Space Utilization` panel is empty for lack of a querier PVC; other PVC-backed rows have volume metrics.
* **Retention and deletion are configured**: compactor `retention_enabled=true`, `delete_request_store=s3`, `limits_config.retention_period=168h`, apply interval 15m. Retention metrics that were MISS at JSON check time are slowly appearing as compactor cycles complete; delete-request counters still await actual delete activity.
* **Bloom planner retention is not active in the observed config**: `bloom_build` has `enabled: true` and `planner.planning_interval: 5m`, with no explicit per-tenant bloom retention shown; `loki_bloomplanner_retention_running=0` and no `loki_bloomplanner_retention_time_seconds_bucket` samples exist.
* **Bloom Gateway has no real filtering traffic yet**: `loki_request_duration_seconds_count` on the gateway has no `FilterChunkRefs` route; filtered/requested sums and querier bloom metrics exist with 0 values; `loki_index_gateway_prefilter_chunks_sum{route="chunk_refs"}` is populated (210). This explains both the no-route panels and the lazy worker/cache metric children.
* **`loki_discarded_samples_total`** is registered as a `CounterVec` but has no label children because no sample discard eventhas occurred. **`loki_distributor_ingester_append_failures_total`** is absent from the v3.7.11 source; the replacement timeoutmetric exists.
* **Disk joins and network labels** are limited by metric labels, not scrape loss: node-exporter and cAdvisor expose different `instance` ports and device formats, and `container_network_transmit_bytes_total` has no `container` label.

## Open questions / data needed

1. **Activity-dependent bloom/retention/deletion series that have not yet appeared live — *unconfirmed* live behavior (source indicates lazy creation).**
   * Still absent after initial live checks: `loki_bloomplanner_retention_time_seconds_bucket`, `loki_bloom_blocks_cache_evicted_total`, `loki_bloom_gateway_*` worker/queue/process histograms, `loki_boltdb_shipper_retention_sweeper_chunk_deleted_duration_seconds_*`, `loki_compactor_delete_requests_{received,processed}_total`, `loki_compactor_deleted_lines`, and `loki_compactor_load_pending_requests_attempts_total{status="fail"}`.
   * Data needed: a controlled workload that (a) performs real Bloom queries through `FilterChunkRefs`, (b) fills and evicts the Bloom blocks cache, (c) lets expired chunks be processed by the compactors’ retention sweeper, (d) submits and processes a delete request, and (e) runs long enough for a Bloom planner retention cycle. Capture `/metrics` and Prometheus before/after to confirm each family/label child appears.
2. **Bloom planner retention configuration — *unconfirmed* intent.** The planner reports `retention_running=0` and exposes no retention-time histogram; current config shows only `planning_interval=5m`. Data needed: the intended `bloom_build`/tenant bloom-retention settings for this values profile (or confirmation that disabled is expected), plus one completed retention run to verify the histogram.
3. **Missing recording rule `loki_cell:bytes:rate1m` — *unconfirmed* owner/source.** The rule is referenced by Bloom Build `Required CPUs to not lag behind` ref B but is absent from the chart’s `loki_rules.yaml`, live Prometheus recording rules/PrometheusRule, and the v3.7.11 mixin sources in the local clone. Data needed: upstream mixin/operator commit or definition that is supposed to supply it, or a decision to add a user-provided rule/replace the panel.
4. **Promtail panel intent — *unconfirmed*.** `Loki / Logs | bad words` requires `promtail_custom_bad_words_total`, while this
chart does not deploy Promtail. Data needed: maintainers’ intent (remove/gate the panel in a Loki-only chart, or document a separate Promtail/Alloy deployment).
5. **Exact `Chunks Flushed/Sec` state at check time — *unconfirmed* timing detail.** The metric families exist and current live increases give flushed ≈1.01, deduped 0 (ratio 0), but the JSON check returned EMPTY. Data needed: re-run the exact dashboard
query with the same time range and `$__rate_interval` used by the check, and inspect raw numerator/denominator samples, to confirm whether both rates were zero at check time or the ratio resolved to an empty/NaN result. The panel should render 0 explicitly either way.
6. **Upstream dashboard maintenance questions — design confirmation needed.**
   * Whether schema-unaware BoltDB rows are intentionally kept for mixed-schema deployments, or should be hidden when TSDB v13is active (currently 14 dead queries).
   * Whether the removed `loki_distributor_ingester_append_failures_total` panel should be migrated to `loki_distributor_ingest
er_append_timeouts_total` or retired.
   * Whether multi-backend and Thanos dashboards should be gated by values so S3-only installations do not ship permanently empty/erroring panels (currently 63 non-S3 MISS + 21 Thanos MISS + 4 hardcoded-uid ERRORs).
