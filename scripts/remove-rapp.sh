#!/usr/bin/env bash
# Cleanly removes an rApp: undeploys and deletes every instance, deprimes,
# then deletes the rApp. Doing it in this order is what keeps ACM and the
# Service Manager free of leftovers that block the next deploy.
#
# Usage: ./scripts/remove-rapp.sh [rapp-name]   (default: hello)
set -euo pipefail
source "$(dirname "$0")/common.sh"
need curl; need python3
pick_kubectl

RAPP="${1:-hello}"
start_rappmanager_forward

JSON=$(curl -s "$RAPPS_URL/$RAPP")
[ -n "$(json_get "$JSON" 'd.get("state","")' 2>/dev/null)" ] || { ok "No rApp named '$RAPP'. Nothing to do."; exit 0; }

for I in $(json_get "$JSON" '" ".join((d.get("rappInstances") or {}).keys())'); do
  S=$(instance_state "$RAPP" "$I")
  log "Instance $I is $S"
  if [ "$S" = "DEPLOYED" ]; then
    log "Undeploying $I"
    curl -s -X PUT "$RAPPS_URL/$RAPP/instance/$I" -H 'Content-Type: application/json' -d '{"deployOrder":"UNDEPLOY"}' >/dev/null
    wait_for 300 undeployed bash -c "curl -s $RAPPS_URL/$RAPP/instance/$I | grep -q '\"state\":\"UNDEPLOYED\"'" \
      || die "Instance $I did not reach UNDEPLOYED. See Troubleshooting in README.md."
  elif [ "$S" != "UNDEPLOYED" ]; then
    die "Instance $I is stuck in '$S'. The rApp Manager cannot remove it.
       See 'Stuck rApps' in README.md."
  fi
  curl -s -X DELETE "$RAPPS_URL/$RAPP/instance/$I" >/dev/null
  ok "Instance $I deleted"
done

if [ "$(rapp_state "$RAPP")" = "PRIMED" ]; then
  log "Depriming"
  OUT=$(curl -s -X PUT "$RAPPS_URL/$RAPP" -H 'Content-Type: application/json' -d '{"primeOrder":"DEPRIME"}')
  echo "$OUT" | grep -q '"message"' && die "Deprime failed: $OUT"
  wait_for 120 commissioned bash -c "curl -s $RAPPS_URL/$RAPP | grep -q '\"state\":\"COMMISSIONED\"'" \
    || die "rApp did not return to COMMISSIONED."
fi

curl -s -X DELETE "$RAPPS_URL/$RAPP" >/dev/null
ok "rApp '$RAPP' removed"
