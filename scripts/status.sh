#!/usr/bin/env bash
# Shows the Non-RT RIC pods, the ACM participants, and the rApps known to the rApp Manager.
set -uo pipefail
source "$(dirname "$0")/common.sh"
pick_kubectl

echo "== Non-RT RIC pods (namespace nonrtric)"
$KUBECTL get pods -n nonrtric
echo
echo "== ACM runtime and participants (namespace onap)"
$KUBECTL get pods -n onap | grep -E 'NAME|clamp' | grep -vE 'Error|ContainerStatusUnknown|Completed'
echo
echo "== rApps"
start_rappmanager_forward
RAPPS_JSON=$(curl -s "$RAPPS_URL")
python3 -I - "$RAPPS_JSON" <<'PY'
import json, sys
rapps = json.loads(sys.argv[1])
if not rapps:
    print("  (none)")
for r in rapps:
    line = "  %s: %s" % (r["name"], r["state"])
    if r.get("reason"):
        line += "  reason: " + r["reason"]
    print(line)
    for i in (r.get("rappInstances") or {}).values():
        line = "    instance %s: %s" % (i["rappInstanceId"], i["state"])
        if i.get("reason"):
            line += "  reason: " + i["reason"]
        print(line)
PY
