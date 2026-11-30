#!/usr/bin/env bash
# For an SMO that is ALREADY installed: adds the in-cluster chartmuseum to the
# ONAP k8s participant's Helm repo allowlist and restarts the participant.
# Not needed if you installed with ./scripts/install-nonrtric.sh.
#
# Note: a later `helm upgrade` of ONAP resets this. To keep it, add the repo to
# policy.policy-clamp-ac-k8s-ppnt.repoList in your ONAP override file.
set -euo pipefail
source "$(dirname "$0")/common.sh"
need python3
pick_kubectl

CM=onap-policy-clamp-ac-k8s-ppnt-configmap
DEPLOY=onap-policy-clamp-ac-k8s-ppnt
REPO=http://chartmuseum.nonrtric.svc.cluster.local:8080
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT

$KUBECTL get cm -n onap "$CM" -o json > "$TMP/cm.json" || die "ConfigMap onap/$CM not found."
if grep -q "$REPO" "$TMP/cm.json"; then ok "chartmuseum is already allowed."; exit 0; fi

cp "$TMP/cm.json" "./${CM}.backup.json"
log "Backup saved to ./${CM}.backup.json"

python3 -I - "$TMP/cm.json" "$REPO" <<'EOF'
import json, re, sys
path, repo = sys.argv[1], sys.argv[2]
cm = json.load(open(path))
done = False
for key, text in cm["data"].items():
    m = re.search(r"^(\s*)repos:\s*\n(\s*)- ", text, re.M)
    if m:
        indent = m.group(2)
        entry = f"{indent}- address: {repo}\n{indent}  repoName: local\n"
        cm["data"][key] = text[:m.end(1) + len("repos:") + 1] + entry + text[m.end(1) + len("repos:") + 1:]
        done = True
        break
if not done:
    sys.exit("Could not find a 'repos:' list in the ConfigMap; edit it by hand.")
for f in ("resourceVersion", "uid", "creationTimestamp", "managedFields"):
    cm["metadata"].pop(f, None)
json.dump(cm, open(path, "w"))
EOF

$KUBECTL replace -f "$TMP/cm.json"
log "Restarting the k8s participant"
$KUBECTL rollout restart -n onap "deploy/$DEPLOY"
$KUBECTL rollout status -n onap "deploy/$DEPLOY" --timeout=300s
ok "chartmuseum added to the allowlist."
