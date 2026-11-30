#!/usr/bin/env bash
# Builds the sample hello-world rApp, then onboards, primes, instantiates and
# deploys it through the rApp Manager.
#
# Usage: ./scripts/deploy-hello-rapp.sh [rapp-name]   (default name: hello)
set -euo pipefail
source "$(dirname "$0")/common.sh"
need curl; need python3
pick_kubectl

RAPP="${1:-hello}"
SRC="$KIT_DIR/rapp-hello-world"
BUILD=$(mktemp -d); trap 'rm -rf "$BUILD"; if [ -n "$PF_PID" ]; then kill $PF_PID 2>/dev/null; fi' EXIT
CSAR="$BUILD/rapp-hello-world.csar"

# 1. Build the package. Every build gets a fresh ACM element UUID and instance
#    name: ACM never lets two instances share an element UUID, even after a
#    failed deploy, so reusing one breaks redeploys.
log "Building the rApp package"
cp -r "$SRC" "$BUILD/src"
UUID=$(python3 -I -c 'import uuid; print(uuid.uuid4())')
sed -i "s/__ELEMENT_UUID__/$UUID/g; s/__SUFFIX__/$(date +%s)/g" "$BUILD/src/Files/Acm/instances/k8s-instance.json"
python3 -I - "$BUILD/src" "$CSAR" <<'EOF'
import os, sys, zipfile
src, out = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
    for root, _, files in os.walk(src):
        for f in sorted(files):
            full = os.path.join(root, f)
            z.write(full, os.path.relpath(full, src))
EOF
ok "Built $(basename "$CSAR") (ACM element $UUID)"

start_rappmanager_forward

if [ -n "$(rapp_state "$RAPP")" ]; then
  die "An rApp named '$RAPP' already exists (state: $(rapp_state "$RAPP")).
       Remove it first: ./scripts/remove-rapp.sh $RAPP   or pick another name."
fi

# 2. Onboard
log "Onboarding rApp '$RAPP'"
curl -sf -X POST "$RAPPS_URL/$RAPP" -F "file=@$CSAR" >/dev/null || die "Onboarding failed."
wait_for 60 commissioned bash -c "[ \"\$(curl -s $RAPPS_URL/$RAPP | grep -o '\"state\":\"[A-Z]*\"')\" = '\"state\":\"COMMISSIONED\"' ]" \
  || die "rApp did not reach COMMISSIONED."
ok "Onboarded (COMMISSIONED)"

# 3. Prime (creates and primes the ACM composition)
log "Priming"
curl -sf -X PUT "$RAPPS_URL/$RAPP" -H 'Content-Type: application/json' -d '{"primeOrder":"PRIME"}' >/dev/null \
  || die "Prime request failed."
wait_for 120 primed bash -c "curl -s $RAPPS_URL/$RAPP | grep -q '\"state\":\"PRIMED\"'" \
  || die "rApp did not reach PRIMED: $(curl -s "$RAPPS_URL/$RAPP" | grep -o '"reason":"[^"]*"')"
ok "Primed"

# 4. Create an instance: which ACM instance and which SME provider/APIs to use
log "Creating rApp instance"
RESP=$(curl -sf -X POST "$RAPPS_URL/$RAPP/instance" -H 'Content-Type: application/json' \
  -d '{"acm":{"instance":"k8s-instance"},"sme":{"providerFunction":"provider-function-1","serviceApis":"api-set-1"}}') \
  || die "Instance creation failed."
INSTANCE=$(json_get "$RESP" 'd["rappInstanceId"]')
ok "Instance $INSTANCE created"

# 5. Deploy
log "Deploying (Helm install through ACM, plus SME API publishing). Takes about 1 minute."
OUT=$(curl -s -X PUT "$RAPPS_URL/$RAPP/instance/$INSTANCE" -H 'Content-Type: application/json' -d '{"deployOrder":"DEPLOY"}')
echo "$OUT" | grep -q '"message"' && die "Deploy request rejected: $OUT"
wait_for 300 deployed bash -c "s=\$(curl -s $RAPPS_URL/$RAPP/instance/$INSTANCE | grep -o '\"state\":\"[A-Z_]*\"'); [ \"\$s\" != '\"state\":\"DEPLOYING\"' ]" || true

STATE=$(instance_state "$RAPP" "$INSTANCE")
if [ "$STATE" = "DEPLOYED" ]; then
  ok "rApp '$RAPP' instance $INSTANCE is DEPLOYED"
  $KUBECTL get pods -n nonrtric | grep -E 'NAME|hello-world' || true
else
  die "Instance ended in state '$STATE'. See Troubleshooting in README.md.
       rApp Manager log:  $KUBECTL logs -n nonrtric rappmanager-0 --tail=50
       k8s participant:   $KUBECTL logs -n onap deploy/onap-policy-clamp-ac-k8s-ppnt --tail=50"
fi
