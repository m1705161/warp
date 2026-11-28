#!/usr/bin/env bash
set -euo pipefail

IMAGE='minio/warp@sha256:72ae1b02216b51bd102b73a6923b597c092a5acc7a655c936c2f31bee897a7c5'
K=(kubectl --context=docker-desktop -n silo-lab)
case ${1:-} in
  4|3) COUNT=$1 ;;
  *) printf 'Usage: bash warp-run.sh 4|3\n' >&2; exit 2 ;;
esac
CONTROL_PLANE=$(kubectl --context=docker-desktop get nodes -l node-role.kubernetes.io/control-plane -o jsonpath='{.items[0].metadata.name}')
OUT="$PWD/warp-results/${COUNT}-nodes"
if [[ -e $OUT ]]; then
  printf 'Results already exist: %s. Move the folder aside before retrying.\n' "$OUT" >&2
  exit 2
fi

# Readiness comes from Kubernetes; no hardcoded Pod IPs.
PODS=$("${K[@]}" get pods -l app=silo --field-selector=status.phase=Running \
  -o 'jsonpath={range .items[*]}{.metadata.name}{" "}{.spec.nodeName}{" "}{.status.podIP}{" "}{.status.conditions[?(@.type=="Ready")].status}{"\n"}{end}' |
  awk '$4 == "True" && NF == 4 { print $1, $2, $3 }')
HOSTS=$(printf '%s\n' "$PODS" | awk 'NF { printf "%s%s:9000", sep, $3; sep="," }')
if [[ $(printf '%s\n' "$PODS" | awk 'NF { n++ } END { print n+0 }') != "$COUNT" ]]; then
  printf 'Expected %s Ready Silo Pods. Found:\n%s\n' "$COUNT" "$PODS" >&2
  exit 1
fi
if [[ $(docker inspect --format '{{.State.Running}}' "$CONTROL_PLANE") != true ]]; then
  printf 'Docker cannot use the network of %s. Check Docker Desktop context and Show system containers.\n' "$CONTROL_PLANE" >&2
  exit 1
fi

mkdir -p "$OUT"
printf '%s\n' "$PODS" | tee "$OUT/targets.txt"
date -u '+%Y-%m-%dT%H:%M:%SZ' | tee "$OUT/start-utc.txt"
# This bucket is deliberately disposable: Warp clears it. Never use lab-files.
docker run --rm --network "container:$CONTROL_PLANE" \
  --mount "type=bind,src=$OUT,dst=/results" \
  -e WARP_ACCESS_KEY="${WARP_ACCESS_KEY:-labadmin}" \
  -e WARP_SECRET_KEY="${WARP_SECRET_KEY:-lab-password-2026}" \
  "$IMAGE" mixed --no-color --host="$HOSTS" --host-select=roundrobin \
  --bucket=warp-silo-benchmark --lookup=path --concurrent=8 --duration=45s \
  --objects=128 --obj.size=256KiB --get-distrib=70 --put-distrib=20 \
  --stat-distrib=0 --delete-distrib=10 --full --analyze.v \
  --benchdata=/results/mixed 2>&1 | tr '\r' '\n' | tee "$OUT/warp.log"
date -u '+%Y-%m-%dT%H:%M:%SZ' | tee "$OUT/end-utc.txt"
