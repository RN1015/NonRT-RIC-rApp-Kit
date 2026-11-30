#!/usr/bin/env bash
# Installs the O-RAN SC SMO (Non-RT RIC + rApp Manager + the ONAP policy/ACM
# parts it needs) using the O-RAN SC it/dep installer and the
# "nonrtric-rapp" flavour shipped in this kit.
#
# Usage: ./scripts/install-nonrtric.sh [path-to-dep] [release|snapshot]
#   path-to-dep  where it/dep is (or will be cloned). Default: ~/dep
#   mode         chart source. Default: snapshot (release charts are not published yet)
set -euo pipefail
source "$(dirname "$0")/common.sh"

DEP_DIR="${1:-$HOME/dep}"
MODE="${2:-snapshot}"
DEP_BRANCH="${DEP_BRANCH:-m-release}"

need git; need python3; need curl
pick_kubectl

if [ ! -d "$DEP_DIR/smo-install" ]; then
  log "Cloning it/dep (branch $DEP_BRANCH) into $DEP_DIR"
  git clone --recursive -b "$DEP_BRANCH" "https://gerrit.o-ran-sc.org/r/it/dep" "$DEP_DIR"
else
  log "Using existing it/dep at $DEP_DIR"
fi

log "Copying the nonrtric-rapp flavour into the installer"
mkdir -p "$DEP_DIR/smo-install/helm-override/nonrtric-rapp"
cp "$KIT_DIR"/flavour/nonrtric-rapp/*.yaml "$DEP_DIR/smo-install/helm-override/nonrtric-rapp/"

log "Setting up Helm 3 and its plugins (may ask for sudo)"
"$DEP_DIR/smo-install/scripts/layer-0/0-setup-helm3.sh"

log "Installing the SMO with the nonrtric-rapp flavour ($MODE mode). This takes 20-40 minutes."
"$DEP_DIR/smo-install/scripts/layer-2/2-install-oran.sh" nonrtric-rapp "$MODE"

log "Waiting for the rApp Manager to become Ready"
$KUBECTL wait -n nonrtric --for=condition=Ready pod/rappmanager-0 --timeout=900s

"$KIT_DIR/scripts/status.sh"
ok "Install finished. Next: ./scripts/deploy-hello-rapp.sh"
