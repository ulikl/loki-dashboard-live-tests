#!/usr/bin/env bash
# Runs INSIDE the sbx sandbox. Creates a k3d cluster and installs kube-prometheus-stack + the
# grafana-community/loki chart with its dashboards, ServiceMonitor and rules enabled.
# Idempotent: re-running upgrades the releases; switching the mode reinstalls Loki.
set -euo pipefail

usage() {
  cat <<EOF
Usage: setup.sh [-m MODE] [-v CHART_VERSION | -c CHART]
  -m, --mode MODE              Monolithic (default) | SimpleScalable | Distributed
  -v, --chart-version VERSION  grafana-community/loki chart version (default: $LOKI_CHART_VERSION)
  -c, --chart PATH             install a local chart (.tgz from 'helm package', or chart dir) instead
  -h, --help
Env overrides: LOKI_MODE LOKI_CHART_VERSION HELM_VERSION K3D_VERSION KUBECTL_VERSION KPS_CHART_VERSION CLUSTER
EOF
}

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BIN="$HOME/.local/bin"
export PATH="$BIN:$PATH"

HELM_VERSION="${HELM_VERSION:-v4.3.3}"
K3D_VERSION="${K3D_VERSION:-v5.9.0}"
KUBECTL_VERSION="${KUBECTL_VERSION:-v1.37.4}"
KPS_CHART_VERSION="${KPS_CHART_VERSION:-96.2.1}"
LOKI_CHART_VERSION="${LOKI_CHART_VERSION:-22.0.1}"
MODE="${LOKI_MODE:-Monolithic}"
CLUSTER="${CLUSTER:-loki-dash}"
PW_FILE="$HOME/grafana-admin.txt"

while (($#)); do
  case "$1" in
    -m | --mode) MODE="${2:?missing value for $1}"; shift 2 ;;
    -v | --chart-version) LOKI_CHART_VERSION="${2:?missing value for $1}"; shift 2 ;;
    -c | --chart) LOKI_CHART="${2:?missing value for $1}"; shift 2 ;;
    -h | --help) usage; exit 0 ;;
    *) echo "unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
done
case "$MODE" in
  Monolithic | SimpleScalable | Distributed) ;;
  *) echo "invalid mode '$MODE'" >&2; usage >&2; exit 2 ;;
esac

log() { printf '\n==> %s\n' "$*"; }

log "Checking Docker engine"
if ! docker info >/dev/null 2>&1; then
  echo "ERROR: no Docker engine reachable inside the sandbox; k3d needs one." >&2
  exit 1
fi

# Sandbox network rules added at creation take a few minutes to propagate.
log "Waiting for egress to registries and download hosts"
start=$SECONDS
for url in https://get.helm.sh/ https://production.cloudfront.docker.com/ \
  https://prod-registry-k8s-io-us-west-2.s3.dualstack.us-west-2.amazonaws.com/; do
  until curl -s -o /dev/null --max-time 5 "$url"; do
    if ((SECONDS - start > 600)); then
      echo "ERROR: $url still blocked after 10 min; check 'sbx --cloud policy ls <sandbox>'" >&2
      exit 1
    fi
    sleep 10
  done
done

if ! command -v python3 >/dev/null; then
  log "Installing python3 (needed by check_dashboards.py)"
  sudo -n apt-get update -qq
  sudo -n apt-get install -y -qq python3-minimal >/dev/null
fi

ARCH="$(uname -m)"
case "$ARCH" in
  x86_64) ARCH=amd64 ;;
  aarch64 | arm64) ARCH=arm64 ;;
  *) echo "unsupported arch $ARCH" >&2; exit 1 ;;
esac
mkdir -p "$BIN"

if ! command -v helm >/dev/null; then
  log "Installing helm $HELM_VERSION"
  curl -fsSL "https://get.helm.sh/helm-${HELM_VERSION}-linux-${ARCH}.tar.gz" \
    | tar -xz -C "$BIN" --strip-components=1 "linux-${ARCH}/helm"
fi
if ! command -v kubectl >/dev/null; then
  log "Installing kubectl $KUBECTL_VERSION"
  curl -fsSL -o "$BIN/kubectl" "https://dl.k8s.io/release/${KUBECTL_VERSION}/bin/linux/${ARCH}/kubectl"
  chmod +x "$BIN/kubectl"
fi
if ! command -v k3d >/dev/null; then
  log "Installing k3d $K3D_VERSION"
  curl -fsSL -o "$BIN/k3d" "https://github.com/k3d-io/k3d/releases/download/${K3D_VERSION}/k3d-linux-${ARCH}"
  chmod +x "$BIN/k3d"
fi

if ! k3d cluster list "$CLUSTER" >/dev/null 2>&1; then
  log "Creating k3d cluster $CLUSTER"
  # The sandbox reaches the internet through the sbx egress proxy; pass it on to k3s' containerd.
  proxy_args=()
  for v in HTTPS_PROXY HTTP_PROXY https_proxy http_proxy; do
    if [[ -n "${!v:-}" ]]; then
      proxy_args+=(-e "$v=${!v}@server:0")
    fi
  done
  if ((${#proxy_args[@]})); then
    proxy_args+=(-e "NO_PROXY=localhost,127.0.0.1,10.0.0.0/8,172.16.0.0/12,192.168.0.0/16,.svc,.cluster.local@server:0")
  fi
  # API on 127.0.0.1 so kubectl/helm bypass the egress proxy (127.0.0.1 is in NO_PROXY).
  # host-gw: the sandbox kernel has no vxlan support, flannel's default backend crash-loops k3s.
  k3d cluster create "$CLUSTER" --agents 0 --wait --timeout 300s \
    --api-port 127.0.0.1:6550 \
    --k3s-arg '--flannel-backend=host-gw@server:0' \
    --k3s-arg '--disable=traefik@server:0' "${proxy_args[@]}"
fi
kubectl config use-context "k3d-$CLUSTER" >/dev/null
k3d cluster start "$CLUSTER" >/dev/null 2>&1 || true   # no-op if running; needed after sandbox resume

log "Waiting for Kubernetes API"
start=$SECONDS
# require several consecutive successes: after a resume the API server restarts once more
ok=0
until ((ok >= 5)); do
  if kubectl get --raw /readyz >/dev/null 2>&1; then ok=$((ok + 1)); else ok=0; fi
  if ((SECONDS - start > 300)); then
    echo "ERROR: Kubernetes API not ready after 5 min" >&2
    exit 1
  fi
  sleep 3
done
kubectl wait --for=condition=Ready node --all --timeout 300s

if [[ ! -s "$PW_FILE" ]]; then
  (umask 077; head -c 18 /dev/urandom | base64 | tr -d '/+=\n' > "$PW_FILE")
fi

log "Installing kube-prometheus-stack $KPS_CHART_VERSION"
helm upgrade --install kps kube-prometheus-stack \
  --repo https://prometheus-community.github.io/helm-charts --version "$KPS_CHART_VERSION" \
  -n monitoring --create-namespace \
  -f "$HERE/values/kps-values.yaml" \
  --set-file grafana.adminPassword="$PW_FILE" \
  --wait --timeout 10m

loki_values=(-f "$HERE/values/loki-common.yaml")
if [[ "$MODE" != Monolithic ]]; then
  log "Deploying SeaweedFS object storage"
  kubectl apply -f "$HERE/manifests/seaweedfs.yaml"
  kubectl -n loki-storage rollout status deploy/seaweedfs --timeout 5m
  # bucket names come from loki.storage.bucketNames in loki-s3.yaml
  weed_cmds="$(sed -n 's/^ *\(chunks\|ruler\|admin\): *\(.*\)/s3.bucket.create -name \2/p' "$HERE/values/loki-s3.yaml")"
  for _ in $(seq 1 30); do
    kubectl -n loki-storage exec -i deploy/seaweedfs -- weed shell <<<"$weed_cmds" >/dev/null 2>&1 && break
    sleep 2
  done
  kubectl -n loki-storage exec -i deploy/seaweedfs -- weed shell <<<"s3.bucket.list"
  loki_values+=(-f "$HERE/values/loki-s3.yaml")
fi
loki_values+=(-f "$HERE/values/loki-${MODE,,}.yaml")

# Reinstall (and drop PVCs) when the mode, chart version or any values file changed since the last
# install: such changes can touch immutable StatefulSet fields (e.g. volumeClaimTemplates).
values_sum_file="$HOME/.loki-values.sha256"
values_files=(); for a in "${loki_values[@]}"; do [[ "$a" == -f ]] || values_files+=("$a"); done
if [[ -n "${LOKI_CHART:-}" ]]; then
  [[ -e "$LOKI_CHART" ]] || { echo "chart not found: $LOKI_CHART" >&2; exit 2; }
  LOKI_CHART_VERSION="$(helm show chart "$LOKI_CHART" | sed -n 's/^version: *//p')"
  chart_src=("$LOKI_CHART"); chart_desc="local chart $LOKI_CHART"
  # a changed local chart may change immutable fields too: include its content in the checksum
  chart_sum="$(if [[ -d "$LOKI_CHART" ]]; then tar -cf - -C "$LOKI_CHART" .; else cat "$LOKI_CHART"; fi | sha256sum)"
else
  chart_src=(loki --repo https://grafana-community.github.io/helm-charts --version "$LOKI_CHART_VERSION")
  chart_desc="grafana-community repo"; chart_sum=""
fi
values_sum="$(cat "${values_files[@]}" <(echo "$MODE $LOKI_CHART_VERSION $chart_sum") | sha256sum | cut -d' ' -f1)"
if helm status loki -n loki >/dev/null 2>&1 && [[ "$(cat "$values_sum_file" 2>/dev/null)" != "$values_sum" ]]; then
  log "Mode, chart version or values changed since the last install: reinstalling Loki"
  helm uninstall loki -n loki --wait
  kubectl delete pvc -n loki --all --wait
fi

log "Installing grafana-community/loki $LOKI_CHART_VERSION ($MODE) from $chart_desc"
helm upgrade --install loki "${chart_src[@]}" \
  -n loki --create-namespace \
  "${loki_values[@]}" \
  --wait --timeout 15m
echo "$values_sum" >"$values_sum_file"

log "Status"
kubectl get pods -n monitoring
kubectl get pods -n loki
echo
echo "Dashboard ConfigMaps:"
kubectl get cm -A -l grafana_dashboard=1 -o custom-columns=NS:.metadata.namespace,NAME:.metadata.name --no-headers
echo
echo "Loki $LOKI_CHART_VERSION deployed in $MODE mode."
echo "Grafana: kubectl port-forward -n monitoring svc/kps-grafana 3000:80"
echo "Login:   admin / \$(cat $PW_FILE)"
