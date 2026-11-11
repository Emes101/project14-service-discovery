#!/usr/bin/env bash
# bootstrap.sh - CLO835 Project 14 (Service-discovery failure clinic), student 136651254
# Requires ONLY: docker, kind, kubectl. Creates the cluster, deploys everything, proves with curl.
set -euo pipefail
cd "$(dirname "$0")"

SID=136651254
CLUSTER="clinic-${SID}"
NS="clinic-${SID}"
START=$(date +%s)
log() { echo -e "\n==> [$(( $(date +%s) - START ))s] $*"; }

log "Checking required tools (docker, kind, kubectl)"
for t in docker kind kubectl; do
  command -v "$t" >/dev/null || { echo "Missing tool: $t"; exit 1; }
done

# HTTP check: use host curl if present, otherwise run curl inside a container (Docker only)
http_get() {
  if command -v curl >/dev/null; then
    curl -fsS -m 5 http://localhost:30080
  else
    docker run --rm --network host curlimages/curl:8.11.0 -fsS -m 5 http://localhost:30080
  fi
}

if kind get clusters 2>/dev/null | grep -qx "$CLUSTER"; then
  log "Cluster $CLUSTER already exists - deleting it for a clean run"
  kind delete cluster --name "$CLUSTER"
fi

log "Creating kind cluster from manifests/kind-config.yaml"
kind create cluster --config manifests/kind-config.yaml --wait 120s

log "Creating namespace"
kubectl apply -f manifests/namespace.yaml

log "Creating DB Secret with a generated password (never stored in git)"
DB_PASSWORD="$(head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n')"
kubectl -n "$NS" create secret generic "mysql-secret-${SID}" \
  --from-literal=MYSQL_ROOT_PASSWORD="$DB_PASSWORD" \
  --dry-run=client -o yaml | kubectl apply -f -
unset DB_PASSWORD

log "Applying manifests"
kubectl apply \
  -f manifests/db-seed-configmap.yaml \
  -f manifests/db-deployment.yaml \
  -f manifests/db-service.yaml \
  -f manifests/web-configmap.yaml \
  -f manifests/web-deployment.yaml \
  -f manifests/web-service.yaml \
  -f manifests/debug-pod.yaml

log "Waiting for the database"
kubectl -n "$NS" rollout status "deploy/db-${SID}" --timeout=300s
log "Waiting for the web tier"
kubectl -n "$NS" rollout status "deploy/web-${SID}" --timeout=300s
kubectl -n "$NS" wait --for=condition=Ready "pod/debug-${SID}" --timeout=120s

log "Curling the NodePort until it returns ${SID} and seeded data"
for i in $(seq 1 30); do
  if OUT=$(http_get 2>/dev/null) && grep -q "${SID}" <<<"$OUT" && grep -q "seeded" <<<"$OUT"; then
    echo "$OUT"
    kubectl -n "$NS" get all
    log "SUCCESS: bootstrap complete"
    exit 0
  fi
  sleep 5
done
echo "FAILED: NodePort did not return ${SID} within the time limit"
exit 1
