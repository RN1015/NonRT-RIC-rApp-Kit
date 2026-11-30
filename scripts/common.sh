#!/usr/bin/env bash
# Shared helpers. Sourced by the other scripts, not run directly.

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RAPPMANAGER_PORT="${RAPPMANAGER_PORT:-18080}"
RAPPS_URL="http://localhost:${RAPPMANAGER_PORT}/rapps"

log()  { echo -e "\e[36m[$(date +%H:%M:%S)]\e[0m $*"; }
ok()   { echo -e "\e[32m[ OK ]\e[0m $*"; }
die()  { echo -e "\e[31m[FAIL]\e[0m $*" >&2; exit 1; }

# Pick a working kubectl: plain kubectl first, then MicroK8s.
pick_kubectl() {
  if [ -n "${KUBECTL:-}" ]; then return; fi
  if command -v kubectl >/dev/null 2>&1 && kubectl get ns >/dev/null 2>&1; then
    KUBECTL="kubectl"
  elif command -v microk8s >/dev/null 2>&1 && microk8s kubectl get ns >/dev/null 2>&1; then
    KUBECTL="microk8s kubectl"
  else
    die "No working kubectl. Check your kubeconfig, or for MicroK8s run:
       sudo usermod -a -G microk8s \$USER   (then log out and back in)"
  fi
}

need() { command -v "$1" >/dev/null 2>&1 || die "'$1' is required but not installed."; }

PF_PID=""
# Port-forward the rApp Manager to localhost:$RAPPMANAGER_PORT unless something
# already answers there. The forward is stopped when the script exits.
start_rappmanager_forward() {
  if curl -s -m 3 -o /dev/null "$RAPPS_URL"; then return; fi
  log "Port-forwarding rApp Manager to localhost:${RAPPMANAGER_PORT}"
  $KUBECTL port-forward -n nonrtric svc/rappmanager "${RAPPMANAGER_PORT}:8080" >/dev/null 2>&1 &
  PF_PID=$!
  trap 'if [ -n "$PF_PID" ]; then kill $PF_PID 2>/dev/null; fi' EXIT
  for _ in $(seq 1 20); do
    curl -s -m 2 -o /dev/null "$RAPPS_URL" && return
    sleep 1
  done
  die "rApp Manager did not answer on localhost:${RAPPMANAGER_PORT}. Is pod nonrtric/rappmanager-0 Running?"
}

# json_get <json> <python expression on d>
json_get() { python3 -I -c "import json,sys; d=json.loads(sys.argv[1]); print($2)" "$1"; }

rapp_state() { json_get "$(curl -s "$RAPPS_URL/$1")" 'd.get("state","")' 2>/dev/null; }
instance_state() { json_get "$(curl -s "$RAPPS_URL/$1/instance/$2")" 'd.get("state","")' 2>/dev/null; }

# wait_for <seconds> <description> <command...>: retry the command until it succeeds.
wait_for() {
  local secs=$1 what=$2; shift 2
  for _ in $(seq 1 $((secs / 5))); do
    if "$@"; then return 0; fi
    sleep 5
  done
  return 1
}
