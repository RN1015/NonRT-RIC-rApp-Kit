# Non-RT RIC + rApp Manager starter kit

This kit installs an O-RAN SC **Non-RT RIC** with the **rApp Manager** on a Kubernetes cluster, then deploys a sample rApp end to end.

It wraps the official O-RAN SC SMO installer ([`it/dep`](https://gerrit.o-ran-sc.org/r/it/dep)). It adds a tested install flavour, the fixes needed for rApp deploys to work, and scripts that deploy and remove rApps in the right order.

The kit was tested on a 20 vCPU / 62 GB Ubuntu 22.04 VM. The rest of the test setup:

| Piece | Version |
|---|---|
| Kubernetes | MicroK8s 1.32 |
| Helm | 3.16 |
| SMO installer | `it/dep`, branch `m-release` |
| rApp Manager | 0.4.1 |
| ONAP ACM runtime | 8.2.0 (ONAP Paris) |

---

## What you get

| Namespace | Component | What it does |
|---|---|---|
| `nonrtric` | **rApp Manager** | Onboards, primes, deploys and removes rApp packages (`.csar`) |
| `nonrtric` | A1 Policy Management Service | Manages A1 policies towards Near-RT RICs (NodePort 30094) |
| `nonrtric` | A1 simulators (6) | Stand-in Near-RT RICs (OSC_2.1.0, STD_1.1.3, STD_2.0.0) |
| `nonrtric` | Information Coordinator Service, DME participant | Data management and exposure (DME) |
| `nonrtric` | Service Manager + CAPIF core, Kong | Service exposure (SME) for rApp APIs |
| `nonrtric` | Non-RT RIC gateway, control panel | API gateway (NodePort 30093) and web UI |
| `nonrtric` | chartmuseum | Helm repo that the rApp Manager uploads rApp charts to |
| `onap` | Policy / ACM runtime + participants | Automation Composition Management, which actually installs rApp Helm charts |
| `onap`, `strimzi-system` | Kafka (Strimzi), Postgres | Messaging and storage for the above |

How an rApp deploy flows:

```
rApp Manager --(ACM REST)--> ACM runtime --(Kafka)--> k8s participant --(helm install)--> your rApp pod
     |                                                       ^
     +--(upload chart)--> chartmuseum -----------------------+
     +--(publish APIs)--> Service Manager / CAPIF (SME)
```

## What's in the kit

```
nonrtric-rapp-kit/
├── README.md                       this file
├── flavour/nonrtric-rapp/          install flavour (Helm overrides) for it/dep
├── scripts/
│   ├── install-nonrtric.sh         clone it/dep and install everything
│   ├── allow-chartmuseum.sh        fix an existing install so rApp charts can deploy
│   ├── status.sh                   pods, ACM participants, rApps
│   ├── deploy-hello-rapp.sh        build and deploy the sample rApp
│   └── remove-rapp.sh              cleanly remove an rApp
├── rapp-hello-world/               sample rApp package source (from O-RAN SC, fixed)
└── LICENSE-oran-sc-rappmanager.txt license of the sample rApp (Apache 2.0)
```

---

## 1. Requirements

- **VM:** Ubuntu 22.04, at least **20 vCPU, 64 GB RAM, 100 GB disk**.
- **Kubernetes 1.30+** with a **default StorageClass**.
- **Helm 3.12 or newer, below 4.0.** The installer sets up Helm and its plugins for you.
- **Tools:** `git`, `curl`, `python3`, `jq`. `yq` is installed by the installer if missing.
- **Internet access** to `nexus3.o-ran-sc.org`, `nexus3.onap.org`, `docker.io`, `ghcr.io` and `gerrit.o-ran-sc.org`.
- **A plain `kubectl` and `helm` on your PATH**, pointed at the cluster. The `it/dep` scripts call `kubectl` and `helm` directly, so `microk8s kubectl` alone isn't enough.

### Kubernetes quick setup (MicroK8s, single node)

Skip this section if you already have a cluster.

```bash
sudo snap install microk8s --classic --channel=1.32/stable
sudo usermod -a -G microk8s $USER && newgrp microk8s
microk8s enable dns
sudo snap install kubectl --classic
mkdir -p ~/.kube && microk8s config > ~/.kube/config && chmod 600 ~/.kube/config
kubectl get nodes        # should show one Ready node
```

`~/.kube/config` gives full admin access to the cluster. Keep it private.

### Default StorageClass (OpenEBS hostpath)

This is the same setup the upstream O-RAN SC guide uses.

```bash
helm repo add openebs https://openebs.github.io/openebs && helm repo update
helm upgrade --install openebs --namespace openebs openebs/openebs --version 4.3.0 --create-namespace \
  --set engines.replicated.mayastor.enabled=false --set engines.local.lvm.enabled=false \
  --set engines.local.zfs.enabled=false --set loki.enabled=false --set alloy.enabled=false --wait
kubectl patch storageclass openebs-hostpath \
  -p '{"metadata":{"annotations":{"storageclass.kubernetes.io/is-default-class":"true"}}}'
```

---

## 2. Install the Non-RT RIC and rApp Manager

```bash
unzip nonrtric-rapp-kit.zip && cd nonrtric-rapp-kit
./scripts/install-nonrtric.sh            # clones it/dep into ~/dep and installs
# or: ./scripts/install-nonrtric.sh /path/to/dep snapshot
```

The script runs these steps:
1. Clones `it/dep` (branch `m-release`, override with `DEP_BRANCH=...`), unless the target directory already holds a checkout.
2. Copies `flavour/nonrtric-rapp/` into `dep/smo-install/helm-override/`.
3. Runs `0-setup-helm3.sh` (Helm plus the deploy and cm-push plugins; asks for sudo).
4. Runs `2-install-oran.sh nonrtric-rapp snapshot`. Release charts aren't published yet, so snapshot is the default.
5. Waits for the rApp Manager, then prints `status.sh`.

**Expect 20 to 40 minutes,** mostly image pulls. If you hit Docker Hub pull limits, see "Manual Image Pulling" in `dep/smo-install/README.md`.

### How the `nonrtric-rapp` flavour differs from upstream

It's based on the upstream `rappmanager` flavour (a smaller install: no CPS, DCAE, SDNC, TEIV or RAN PM), with two changes:

- **The in-cluster chartmuseum is on the k8s participant's Helm allowlist.** Upstream leaves it out, so every rApp deploy fails with `Helm Repository/Protocol is not permitted`.
- **The A1 simulators are kept**, so you can try A1 policies without a real Near-RT RIC.

### Already have an SMO installed?

Skip the install and run this once:

```bash
./scripts/allow-chartmuseum.sh
```

It adds `http://chartmuseum.nonrtric.svc.cluster.local:8080` to the `onap-policy-clamp-ac-k8s-ppnt` configmap and restarts that participant. A backup of the configmap is saved in the current directory.

A later `helm upgrade` of ONAP resets this change. To make it stick, add the repo under `policy.policy-clamp-ac-k8s-ppnt.repoList.helm.repos` in your ONAP override file.

---

## 3. Check it's running

```bash
./scripts/status.sh
```

Every pod in `nonrtric` should be `Running`, apart from the Kong `init-migrations` job, which shows `Completed`. The `clamp` pods in `onap` should be `Running` too. A fresh install lists no rApps.

The scripts find `kubectl` automatically: plain `kubectl` first, then `microk8s kubectl`. To force one, set `KUBECTL="..."`. They reach the rApp Manager through a temporary port-forward on `localhost:18080`; change the port with `RAPPMANAGER_PORT=...`.

---

## 4. Deploy the sample rApp

```bash
./scripts/deploy-hello-rapp.sh          # rApp name "hello"; pass another name as $1
```

Expected output, in about a minute:

```
[ OK ] Built rapp-hello-world.csar (ACM element 7620...)
[ OK ] Onboarded (COMMISSIONED)
[ OK ] Primed
[ OK ] Instance b038... created
[ OK ] rApp 'hello' instance b038... is DEPLOYED
hello-world-chart-deployment-...   1/1   Running
```

To check that the rApp answers:

```bash
kubectl run curltest -n nonrtric --rm -i --restart=Never --image=curlimages/curl:8.10.1 --quiet -- \
  curl -s http://hello-world-chart-service.nonrtric:8080/helloworld/v1
# Hello from /helloworld/v1
```

### What the script does (the rApp Manager API)

You can make the same calls by hand. First run `kubectl port-forward -n nonrtric svc/rappmanager 18080:8080`, then:

```bash
R=http://localhost:18080/rapps
curl -X POST $R/hello -F "file=@rapp-hello-world.csar"                                       # onboard   -> COMMISSIONED
curl -X PUT  $R/hello -H 'Content-Type: application/json' -d '{"primeOrder":"PRIME"}'         # prime     -> PRIMED
curl -X POST $R/hello/instance -H 'Content-Type: application/json' \
  -d '{"acm":{"instance":"k8s-instance"},"sme":{"providerFunction":"provider-function-1","serviceApis":"api-set-1"}}'
                                                                                              # returns rappInstanceId
curl -X PUT  $R/hello/instance/<id> -H 'Content-Type: application/json' -d '{"deployOrder":"DEPLOY"}'   # -> DEPLOYED
curl $R/hello                                                                                  # check state
```

To build the package by hand, zip the **contents** of `rapp-hello-world/`, not the folder itself, into a `.csar`. First replace `__ELEMENT_UUID__` and `__SUFFIX__` in `Files/Acm/instances/k8s-instance.json` with a new UUID and any unique string.

---

## 5. Remove an rApp

```bash
./scripts/remove-rapp.sh hello
```

The order matters: **undeploy, then delete the instance, then deprime, then delete the rApp.** Removing things any other way, such as deleting pods or Helm releases by hand, leaves records behind in ACM and the Service Manager that block the next deploy. Always remove rApps through the rApp Manager.

---

## 6. Connect a real Near-RT RIC (A1)

The A1 simulators only stand in for Near-RT RICs. To manage a real one through the A1 Policy Management Service (A1PMS):

1. **It must be reachable from the cluster.** On the O-RAN SC Near-RT RIC, A1 is served by the A1 mediator, typically `http://<ric-host>:10000`.
2. **It must speak a supported A1 version.** `STD_2.0.0` (O-RAN A1-P v2) is the usual one; the OSC version also works.
3. **Register it with A1PMS.** Add it to the `ric` list in the `policymanagementservice` configmap (`application_configuration.json`) in `nonrtric`:
   ```json
   { "name": "my-nearrt-ric", "baseUrl": "http://<ric-host>:10000", "managedElementIds": [] }
   ```
   Then restart `policymanagementservice-0`. Alternatively, `GET`/`PUT /a1-policy/v2/configuration` on NodePort 30094 updates the list live.

This flavour has no A1 controller (SDNC), so A1PMS talks to the RIC directly. Check that it's connected with `curl http://<node-ip>:30094/a1-policy/v2/rics`.

---

## 7. Writing your own rApp

Start from `rapp-hello-world/`:

```
asd.mf, TOSCA-Metadata/, Definitions/      package metadata (change names and IDs)
Artifacts/Deployment/HELM/<chart>.tgz      your Helm chart, uploaded to chartmuseum on onboarding
Files/Acm/definition/compositions.json     ACM composition (normally unchanged)
Files/Acm/instances/k8s-instance.json      how ACM installs your chart  <-- see below
Files/Sme/providers/*.json                 SME provider registration
Files/Sme/serviceapis/*.json               APIs your rApp publishes through CAPIF
```

Watch these points in `k8s-instance.json`:

| Field | Must be |
|---|---|
| element `id` | A **new UUID for every deploy attempt**. ACM refuses an element UUID it has seen before, even from a failed attempt. `deploy-hello-rapp.sh` generates one automatically. |
| `repository.address` | `http://chartmuseum.nonrtric.svc.cluster.local:8080`, which must be on the participant's allowlist (see section 2). |
| `podName` | A **prefix of the pod name your chart actually creates**. The participant waits for a pod with that prefix. If none appears, it marks the deploy failed even though the chart installed. |
| `releaseName`, `namespace` | Unique per rApp, so releases don't collide. |
| `apiName` (SME files) | Unique across everything published in the Service Manager. |

---

## Troubleshooting

Logs worth checking:

```bash
kubectl logs -n nonrtric rappmanager-0 --tail=100
kubectl logs -n onap deploy/onap-policy-clamp-ac-k8s-ppnt --tail=100
kubectl logs -n onap deploy/onap-policy-clamp-runtime-acm --tail=100
```

| Error | Cause | Fix |
|---|---|---|
| `Unable to deploy ACM`, and the rApp Manager log says `UUID already used` | The ACM element UUID belongs to an old instance | Use a new UUID. The script does this for you. |
| `Unable to deploy SME`, and the log says `service with identical apiName is already published` | A previous run left the API published | Remove the old rApp properly, or delete the API (see below), or rename `apiName` |
| k8s participant log: `Helm Repository/Protocol is not permitted` | chartmuseum isn't on the allowlist | `./scripts/allow-chartmuseum.sh` |
| k8s participant log: `Status of Pod <x> is empty`, then `Installation of Helm chart failed` | `podName` doesn't match the real pod name | Set `podName` to a prefix of the real pod name |
| `Participant ... is OFFLINE` | A participant pod is restarting or lost Kafka | Wait a minute and retry, or restart that participant |
| `ASD descriptor already exists` | An rApp with that package is already onboarded | `./scripts/remove-rapp.sh <name>` first |
| `State transition from X to Y is not permitted` | Steps run out of order | Follow the order in sections 4 and 5 |

### Stuck rApps

The rApp Manager keeps rApps **only in memory**. If one is stuck and `remove-rapp.sh` can't remove it:

1. **Clean up its ACM records** through the ACM runtime API. Port-forward it with `kubectl port-forward -n onap svc/policy-clamp-runtime-acm 16969:6969`. The login is in the runtime's own config:
   ```bash
   kubectl exec -n onap deploy/onap-policy-clamp-runtime-acm -- \
     sh -c 'grep -rh -A2 "user:" /opt/app/policy/clamp/etc/mounted/' | head -4
   ```
   Then, with `A=http://localhost:16969/onap/policy/clamp/acm/v2`:
   - List compositions: `GET $A/compositions`
   - List a composition's instances: `GET $A/compositions/<id>/instances`
   - Undeploy an instance: `PUT $A/compositions/<id>/instances/<iid>` with `{"deployOrder":"UNDEPLOY"}`
   - Delete the instance: `DELETE $A/compositions/<id>/instances/<iid>`
   - Deprime the composition: `PUT $A/compositions/<id>` with `{"primeOrder":"DEPRIME"}`
   - Delete the composition: `DELETE $A/compositions/<id>`

   If an undeploy fails because its Helm release no longer exists, install the chart again under the same release name and namespace, then retry the undeploy.
2. **Delete leftover SME APIs.** Port-forward with `kubectl port-forward -n nonrtric svc/servicemanager 18095:8095`, then:
   - List: `GET http://localhost:18095/published-apis/v1/<APF_id>/service-apis`
   - Delete: `DELETE http://localhost:18095/published-apis/v1/<APF_id>/service-apis/<apiId>`
3. **Reset the rApp Manager:** `kubectl delete pod -n nonrtric rappmanager-0`. This forgets **all** rApps, so first undeploy any you want to keep.

ACM 8.2.0 can't recover an instance stuck in `UNDEPLOYED` with a `FAILED` result: it rejects every order. Such an instance is harmless and can be left alone. Just don't reuse its element UUID.

---

## Uninstall everything

```bash
~/dep/smo-install/scripts/uninstall-all.sh
```

## References

- SMO installer: https://gerrit.o-ran-sc.org/r/it/dep (`smo-install/README.md`)
- rApp Manager and sample rApps: https://gerrit.o-ran-sc.org/r/nonrtric/plt/rappmanager
- Non-RT RIC docs: https://docs.o-ran-sc.org/projects/o-ran-sc-nonrtric/en/latest/
