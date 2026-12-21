#!/bin/bash
# Renders the charts with their optional features switched on, and with the keys that newer
# chart versions added removed (what "helm upgrade --reuse-values" passes for an older release).
# Run by .github/workflows/helm-charts.yml; needs helm. A template error fails the run.

set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"

render() {
    echo "helm template $*"
    helm template test "$@" > /dev/null
}

# must_fail "<text expected in the error>" <chart> [options]
must_fail() {
    local expected=$1 out
    shift
    echo "helm template $* (must be refused: $expected)"
    if out=$(helm template test "$@" 2>&1); then
        echo "::error::rendered although it must be refused: $*"
        exit 1
    fi
    if ! grep -qF "$expected" <<< "$out"; then
        echo "::error::refused for another reason than expected: $*"
        echo "$out"
        exit 1
    fi
}

hostpath=(--set nodeName=n1 --set pvRoot.hostPath=/mnt/x --set pvRoot.hostPathType=Directory)

render aramid-relay "${hostpath[@]}" --set serviceAVMProtocol.type=NodePort \
    --set serviceAVMProtocol.externalTrafficPolicy=Local --set serviceAVMInternal.enabled=true \
    --set configOverrides.Archival=true --set deployment.fastCatchup=false
render aramid-relay --set debug=true --set deployment.fastCatchup=false
render aramid-relay --set configOverrides=null --set serviceAVMInternal=null --set tolerations=null \
    --set deployment.fastCatchup=null --set deployment.terminationGracePeriodSeconds=null \
    --set deployment.startupFailureThreshold=null --set deployment.startupAnswerFailureThreshold=null \
    --set pvRoot.hostPathType=null --set serviceAVMProtocol.externalTrafficPolicy=null
render aramid-relay --set debug=null --set configOverrides.Archival=true --set deployment.fastCatchup=false
out=$(helm template test aramid-relay --set debug=null --set deployment.fastCatchup=false)
if ! grep -q "goal node start & wait" <<< "$out"; then
    echo "::error::aramid-relay: fastCatchup=false without a debug value does not use the chart's start script"
    exit 1
fi
must_fail "needs deployment.fastCatchup=false" aramid-relay --set configOverrides.Archival=true
must_fail "needs deployment.fastCatchup=false" aramid-relay --set configOverrides.archival=true
must_fail "nodeName must be set" aramid-relay --set pvRoot.hostPath=/mnt/x
# without a host path an empty or missing class means the default class of the cluster: the
# key is left out; a class name is always rendered as a string
for chart in aramid-relay voimain-relay aramid-indexer voimain-indexer algorand-indexer; do
    key=pvcRoot; [[ $chart == *-indexer ]] && key=pvcDB
    for class in "" null; do
        out=$(helm template test "$chart" --set "$key.storageClassName=$class")
        if grep -q 'storageClassName: *$' <<< "$out" || grep -q 'storageClassName: ""' <<< "$out"; then
            echo "::error::$chart: storage class '$class' without a host path must leave storageClassName out"
            exit 1
        fi
    done
    out=$(helm template test "$chart" --set-string "$key.storageClassName=123")
    if ! grep -q 'storageClassName: "123"' <<< "$out"; then
        echo "::error::$chart: a storage class name must be rendered as a string"
        exit 1
    fi
done

render voimain-relay "${hostpath[@]}" --set serviceAVMProtocol.type=NodePort \
    --set serviceAVMProtocol.externalTrafficPolicy=Local --set serviceAVMInternal.enabled=true \
    --set configOverrides.Archival=true --set deployment.startupRequiresSync=false
render voimain-relay --set configOverrides=null --set serviceAVMInternal=null \
    --set deployment.startupRequiresSync=null --set deployment.startupAnswerFailureThreshold=null \
    --set pvRoot.hostPathType=null --set serviceAVMProtocol.externalTrafficPolicy=null
must_fail "needs deployment.startupRequiresSync=false" voimain-relay --set configOverrides.Archival=true
must_fail "nodeName must be set" voimain-relay --set pvRoot.hostPath=/mnt/x

for chart in aramid-indexer voimain-indexer algorand-indexer; do
    render "$chart" --set nodeName=n1 --set hostPathType=Directory --set pvDB.hostPath=/mnt/x/db \
        --set pvConduit.hostPath=/mnt/x/conduit --set pvFollowNode.hostPath=/mnt/x/follow
    render "$chart" --set hostPathType=null --set deploymentIndexer.command=null
    render "$chart" --set deploymentConduit.command=null --set deploymentConduit.extraInitContainers=null \
        --set deploymentIndexer.extraInitContainers=null
    for part in deploymentConduit deploymentIndexer; do
        out=$(helm template test "$chart" --set debug=true --set "$part.extraInitContainers[0].name=extra-one" \
            --set "$part.extraInitContainers[0].image=busybox:1.37")
        if ! grep -q -- 'name: extra-one' <<< "$out"; then
            echo "::error::$chart: $part.extraInitContainers is not rendered (debug mode)"
            exit 1
        fi
        out=$(helm template test "$chart" --set "$part.extraInitContainers[0].name=extra-one" \
            --set "$part.extraInitContainers[0].image=busybox:1.37")
        # follower node, conduit and indexer each keep their own waiting init container
        if ! grep -q -- 'name: extra-one' <<< "$out" || [ "$(grep -c -- '- name: wait-for-' <<< "$out")" != 3 ]; then
            echo "::error::$chart: $part.extraInitContainers must come in addition to the waiting init container"
            exit 1
        fi
    done
    out=$(helm template test "$chart" --set-string 'deploymentConduit.command={/bin/bash,-ec,exec conduit}')
    if ! grep -q -- '- "exec conduit"' <<< "$out"; then
        echo "::error::$chart: deploymentConduit.command is not rendered"
        exit 1
    fi
    # every item of the command is a string, also one that looks like a number
    out=$(helm template test "$chart" --set-string 'deploymentIndexer.command={sleep,3600}')
    if ! grep -q -- '- "3600"' <<< "$out"; then
        echo "::error::$chart: deploymentIndexer.command is not rendered as strings"
        exit 1
    fi
    # an empty or missing class of a host-path volume must be rendered as "", on both sides
    for class in "" null; do
        out=$(helm template test "$chart" --set nodeName=n1 --set pvDB.hostPath=/mnt/x/db \
            --set "pvcDB.storageClassName=$class")
        if [ "$(grep -c 'storageClassName: ""' <<< "$out")" != 2 ]; then
            echo "::error::$chart: storage class '$class' of the host-path DB volume is not rendered as \"\""
            exit 1
        fi
    done
    render "$chart" --set nodeName=n1 --set pvDB.hostPath=/mnt/x/db --set pvcDB.accessMode=ReadWriteOncePod
done
# the indexer API container: started directly by the two charts whose image script cannot be
# executed as it is, by the image entrypoint in the aramid chart
for chart in voimain-indexer algorand-indexer; do
    out=$(helm template test "$chart")
    if ! grep -q -- '- "exec algorand-indexer daemon"' <<< "$out"; then
        echo "::error::$chart: the default command of the indexer container is missing"
        exit 1
    fi
done
out=$(helm template test aramid-indexer)
if grep -q 'algorand-indexer daemon' <<< "$out"; then
    echo "::error::aramid-indexer: the indexer container must use the image entrypoint by default"
    exit 1
fi
# the soldier: an image by digest only, the Secrets named, never more than one replica
digest="sha256:$(printf 'a%.0s' {1..64})"
soldier=(--set "image.digest=$digest" --set config.existingSecret=env --set redis.auth.existingSecret=redis)
render aramid-soldier "${soldier[@]}" --set secureConfigKey.existingSecret=key --set logs.persistence=true \
    --set 'networkPolicy.soldierEgress[0].ports[0].port=443' --set 'extraEnv[0].name=X' --set 'extraEnv[0].value=y' \
    --set 'nodeSelector.disk=ssd' --set 'imagePullSecrets[0].name=pull' --set killSwitchPod.enabled=true
render aramid-soldier "${soldier[@]}" --set redis.enabled=false --set networkPolicy.enabled=false \
    --set state.existingClaim=mine --set logs.persistence=true --set logs.existingClaim=mylogs
render aramid-soldier "${soldier[@]}" --set redis.persistence.existingClaim=myredis --set redis.image.digest=
render aramid-soldier "${soldier[@]}" --set killSwitchPod.enabled=true --set redis.enabled=false --set 'tolerations[0].key=k'
render aramid-soldier "${soldier[@]}" --set killSwitchPod.enabled=true --set 'killSwitchPod.tolerations[0].key=k' \
    --set 'killSwitchPod.affinity.nodeAffinity.requiredDuringSchedulingIgnoredDuringExecution.nodeSelectorTerms[0].matchExpressions[0].key=k' \
    --set 'killSwitchPod.affinity.nodeAffinity.requiredDuringSchedulingIgnoredDuringExecution.nodeSelectorTerms[0].matchExpressions[0].operator=Exists' \
    --set redis.maxmemory=500mb --set 'podAnnotations.a=b'
must_fail "image.digest must be set" aramid-soldier --set config.existingSecret=env --set redis.auth.existingSecret=redis
must_fail "image.digest must be set" aramid-soldier "${soldier[@]}" --set image.digest=latest
must_fail "image.digest must be set" aramid-soldier "${soldier[@]}" --set "image.digest=sha256:$(printf 'A%.0s' {1..64})"
must_fail "config.existingSecret must name" aramid-soldier --set "image.digest=$digest" --set redis.auth.existingSecret=redis
must_fail "redis.auth.existingSecret must name" aramid-soldier --set "image.digest=$digest" --set config.existingSecret=env
# the soldier and Redis are StatefulSets of one replica (a new pod only after the old one is gone), nothing else runs
# by default; the kill switch pod is an opt-in Deployment
out=$(helm template test aramid-soldier "${soldier[@]}")
if ! grep -q "image: scholtz2/aramid-soldier-app@$digest" <<< "$out" || grep -q 'replicas: [^1]' <<< "$out" \
    || [ "$(grep -c '^kind: StatefulSet' <<< "$out")" != 2 ] || [ "$(grep -c 'podManagementPolicy: OrderedReady' <<< "$out")" != 2 ] \
    || grep -q '^kind: \(Deployment\|Pod\|DaemonSet\|ReplicaSet\)$' <<< "$out" || grep -q 'kill-switch' <<< "$out"; then
    echo "::error::aramid-soldier: the soldier must run its image by digest in a StatefulSet of one replica, with no other workload by default"
    exit 1
fi
out=$(helm template test aramid-soldier "${soldier[@]}" --set killSwitchPod.enabled=true)
if [ "$(grep -c '^kind: Deployment' <<< "$out")" != 1 ] || ! grep -q 'name: test-aramid-soldier-kill-switch$' <<< "$out" \
    || ! grep -q 'command: \["sleep", "infinity"\]' <<< "$out" || [ "$(grep -c 'readOnlyRootFilesystem: true' <<< "$out")" -lt 5 ]; then
    echo "::error::aramid-soldier: killSwitchPod.enabled must add one read-only Deployment that runs no soldier"
    exit 1
fi
if ! grep -q 'readOnlyRootFilesystem: true' <<< "$out" || grep -q 'readOnlyRootFilesystem: false' <<< "$out" \
    || ! grep -q 'automountServiceAccountToken: false' <<< "$out" || grep -q 'kind: Secret' <<< "$out"; then
    echo "::error::aramid-soldier: every container must be read-only without a service account token, and the chart must create no Secret"
    exit 1
fi
# the kill switch pod is scheduled like the soldier unless it has its own scheduling
out=$(helm template test aramid-soldier "${soldier[@]}" --set killSwitchPod.enabled=true --set nodeSelector.pool=soldier \
    --set killSwitchPod.nodeSelector.pool=other)
if [ "$(grep -c 'pool: soldier' <<< "$out")" != 2 ] || [ "$(grep -c 'pool: other' <<< "$out")" != 1 ]; then
    echo "::error::aramid-soldier: killSwitchPod.nodeSelector must replace the soldier's nodeSelector for the kill switch pod only"
    exit 1
fi
out=$(helm template test aramid-soldier "${soldier[@]}" --set killSwitchPod.enabled=true --set nodeSelector.pool=soldier)
if [ "$(grep -c 'pool: soldier' <<< "$out")" != 3 ]; then
    echo "::error::aramid-soldier: without killSwitchPod.nodeSelector the kill switch pod takes the soldier's"
    exit 1
fi
# egress rules keep DNS and the release's Redis reachable
out=$(helm template test aramid-soldier "${soldier[@]}" --set 'networkPolicy.soldierEgress[0].ports[0].port=443')
if ! grep -q 'port: 53' <<< "$out" || ! grep -q 'port: 6379' <<< "$(sed -n '/^  name: test-aramid-soldier$/,/^---/p' <<< "$out")"; then
    echo "::error::aramid-soldier: networkPolicy.soldierEgress must keep DNS and the release's Redis reachable"
    exit 1
fi
# without a Redis of the chart, nothing waits for it
out=$(helm template test aramid-soldier "${soldier[@]}" --set redis.enabled=false)
if grep -q 'wait-for-redis' <<< "$out" || grep -q 'component: redis' <<< "$out"; then
    echo "::error::aramid-soldier: redis.enabled=false must render no Redis and no wait for it"
    exit 1
fi
# the web application of the bridge: an image by digest only, config.json byte for byte
webConfig=$(mktemp)
trap 'rm -f "$webConfig"' EXIT
printf '{\n  "mainNetwork": 101003,\n  "branch": "beta"\n}\n' > "$webConfig"
web=(--set "image.digest=$digest" --set-file "configJson=$webConfig")
render aramid-bridge-web "${web[@]}"
render aramid-bridge-web "${web[@]}" --set ingress.enabled=true --set 'ingress.hosts={a.example.com,b.example.com}' \
    --set ingress.className=cilium --set 'ingress.annotations.cert-manager\.io/cluster-issuer=letsencrypt' \
    --set ingress.tls.secretName=web-tls --set replicaCount=2 --set 'tolerations[0].key=k' --set nodeSelector.pool=web
render aramid-bridge-web "${web[@]}" --set ingress.enabled=true --set 'ingress.hosts={a.example.com}' --set ingress.tls.enabled=false
render aramid-bridge-web "${web[@]}" --set resources=null --set podAnnotations=null --set image.pullPolicy=null
must_fail "image.digest must be set" aramid-bridge-web --set-file "configJson=$webConfig"
must_fail "image.digest must be set" aramid-bridge-web "${web[@]}" --set image.digest=latest
must_fail "configJson must be set" aramid-bridge-web --set "image.digest=$digest"
must_fail "configJson is not a JSON object" aramid-bridge-web --set "image.digest=$digest" --set-string 'configJson=not json'
must_fail "ingress.hosts must name" aramid-bridge-web "${web[@]}" --set ingress.enabled=true
# a text that starts like an object but does not parse fails with the parser's message; a real key
# named Error is not a parse error
webConfig2=$(mktemp)
printf '{"a":' > "$webConfig2"
must_fail "unexpected end of JSON input" aramid-bridge-web --set "image.digest=$digest" --set-file "configJson=$webConfig2"
printf '{"Error": "text"}' > "$webConfig2"
render aramid-bridge-web --set "image.digest=$digest" --set-file "configJson=$webConfig2"
rm -f "$webConfig2"
out=$(helm template test aramid-bridge-web "${web[@]}")
# config.json as one quoted string, with the line breaks of the file (the last one too)
if ! grep -q "image: scholtz2/aramid-bridge-web-app@$digest" <<< "$out" \
    || ! grep -qF 'config.json: "{\n  \"mainNetwork\": 101003,\n  \"branch\": \"beta\"\n}\n"' <<< "$out" \
    || [ "$(grep -c 'readOnlyRootFilesystem: true' <<< "$out")" != 1 ] || grep -q '^kind: \(Secret\|Ingress\)' <<< "$out" \
    || grep -q '^        helm.sh/chart' <<< "$out"; then
    echo "::error::aramid-bridge-web: the image must run by digest, read-only, with config.json as it was given, no chart version on the pod, and no Secret or Ingress by default"
    exit 1
fi
out=$(helm template test aramid-bridge-web "${web[@]}" --set replicaCount=0)
if ! grep -q '^  replicas: 0$' <<< "$out"; then
    echo "::error::aramid-bridge-web: replicaCount=0 must stop the pods"
    exit 1
fi

# the explorer of the bridge: images by digest only, the Secret named, the migration as a pre-upgrade hook
explorer=(--set "api.image.digest=$digest" --set "daemon.image.digest=$digest" --set existingSecret=explorer)
render aramid-explorer "${explorer[@]}"
render aramid-explorer "${explorer[@]}" --set ingress.enabled=true --set ingress.host=e.example.com --set ingress.className=cilium \
    --set config.ENVIRONMENT=staging --set config.MONITOR_POLL_INTERVAL=30 --set killSwitch.mnemonicSecret=ks \
    --set killSwitch.algodTokenSecret=algod --set postgres.persistence.volumeName=pv1 --set postgres.persistence.storageClassName=manual \
    --set 'networkPolicy.extraApiFrom[0].podSelector.matchLabels.app=proxy' --set 'networkPolicy.extraDaemonEgress[0].ports[0].port=8443'
render aramid-explorer "${explorer[@]}" --set ingress.enabled=true --set ingress.host=e.example.com --set ingress.admin.blocked=false \
    --set 'ingress.admin.annotations.nginx\.ingress\.kubernetes\.io/whitelist-source-range=127.0.0.1/32' --set ingress.tls.enabled=false
render aramid-explorer "${explorer[@]}" --set postgres.enabled=false --set migration.enabled=false --set networkPolicy.enabled=false
render aramid-explorer "${explorer[@]}" --set postgres.enabled=false --set networkPolicy.ingressNamespace= --set networkPolicy.metricsNamespace= \
    --set networkPolicy.restrictDaemonEgress=false
render aramid-explorer "${explorer[@]}" --set nodeSelector.pool=explorer --set 'tolerations[0].key=k' \
    --set 'affinity.nodeAffinity.requiredDuringSchedulingIgnoredDuringExecution.nodeSelectorTerms[0].matchExpressions[0].key=k' \
    --set 'imagePullSecrets[0].name=pull' --set podAnnotations.a=b --set postgres.image.digest= --set-string postgres.image.tag=18
out=$(helm template test aramid-explorer "${explorer[@]}" --set postgres.persistence.existingClaim=mydata)
if grep -q '^kind: PersistentVolumeClaim' <<< "$out" || ! grep -q 'claimName: mydata$' <<< "$out"; then
    echo "::error::aramid-explorer: postgres.persistence.existingClaim must be used instead of a created claim"
    exit 1
fi
# a prepared volume without a class: the default class of the cluster must not be filled in
out=$(helm template test aramid-explorer "${explorer[@]}" --set postgres.persistence.volumeName=pv1)
if ! grep -q '^  storageClassName: ""$' <<< "$out" || ! grep -q '^  volumeName: "pv1"$' <<< "$out"; then
    echo "::error::aramid-explorer: a claim bound to a volume by name needs storageClassName \"\" when no class is given"
    exit 1
fi
out=$(helm template test aramid-explorer "${explorer[@]}")
if grep -q 'storageClassName' <<< "$out"; then
    echo "::error::aramid-explorer: without a class and a volume name the claim must leave storageClassName out"
    exit 1
fi
# numbers of a values file are floats for Helm: they must reach the pods without an exponent
explorerValues=$(mktemp)
trap 'rm -f "$webConfig" "$explorerValues"' EXIT
printf 'config:\n  BLOCK: 1627658\n  SIZE: 10485760\n  RATIO: 0.01\n  FLAG: true\n  TEXT: "a b"\n  LIST: [{a: 1}]\n' > "$explorerValues"
out=$(helm template test aramid-explorer "${explorer[@]}" --values "$explorerValues")
for line in '"BLOCK": "1627658"' '"SIZE": "10485760"' '"RATIO": "0.01"' '"FLAG": "true"' '"TEXT": "a b"' '"LIST": "[{\"a\":1}]"'; do
    if [ "$(grep -cF "  $line" <<< "$out")" != 2 ]; then
        echo "::error::aramid-explorer: config must be written as plain strings in both ConfigMaps ($line)"
        exit 1
    fi
done
# the migration: before an upgrade only with the PostgreSQL of the release, before the install too with an external one
must_fail "the daemon could not reach your PostgreSQL" aramid-explorer "${explorer[@]}" --set postgres.enabled=false
out=$(helm template test aramid-explorer "${explorer[@]}" --set postgres.enabled=false --set 'networkPolicy.extraDaemonEgress[0].ports[0].port=5432')
if [ "$(grep -c 'helm.sh/hook: pre-install,pre-upgrade$' <<< "$out")" != 2 ] || grep -q 'wait-for-postgres' <<< "$out"; then
    echo "::error::aramid-explorer: with postgres.enabled=false the migration must also run before the install"
    exit 1
fi
out=$(helm template test aramid-explorer "${explorer[@]}" --set api.replicaCount=0)
if ! grep -q '^  replicas: 0$' <<< "$out" || grep -q '^        helm.sh/chart' <<< "$out"; then
    echo "::error::aramid-explorer: api.replicaCount=0 must stop the API pods, and no pod template carries the chart version"
    exit 1
fi
render aramid-explorer "${explorer[@]}" --set config=null --set endpointsSecret=null --set podAnnotations=null --set api.resources=null --set daemon.resources=null \
    --set migration.resources=null --set postgres.resources=null --set postgres.maxConnections=null \
    --set migration.activeDeadlineSeconds=null --set networkPolicy.extraApiFrom=null --set networkPolicy.extraDaemonEgress=null
must_fail "api.image.digest must be set" aramid-explorer --set "daemon.image.digest=$digest" --set existingSecret=explorer
must_fail "daemon.image.digest must be set" aramid-explorer --set "api.image.digest=$digest" --set existingSecret=explorer
must_fail "api.image.digest must be set" aramid-explorer "${explorer[@]}" --set api.image.digest=latest
must_fail "existingSecret must name" aramid-explorer --set "api.image.digest=$digest" --set "daemon.image.digest=$digest"
must_fail "ingress.host must be set" aramid-explorer "${explorer[@]}" --set ingress.enabled=true
out=$(helm template test aramid-explorer "${explorer[@]}" --set config.API_PORT=1 --set config.N=30)
if grep -q '^kind: \(Secret\|Ingress\)' <<< "$out" || [ "$(grep -c 'helm.sh/hook: pre-upgrade' <<< "$out")" != 2 ] \
    || [ "$(grep -c 'automountServiceAccountToken: false' <<< "$out")" != 4 ] || [ "$(grep -c 'name: wait-for-postgres' <<< "$out")" != 3 ] || grep -q 'API_PORT": "1"' <<< "$out" \
    || [ "$(grep -c '  "N": "30"' <<< "$out")" != 2 ] || grep -q 'image: scholtz2/[^@]*$' <<< "$out"; then
    echo "::error::aramid-explorer: no Secret or Ingress by default, the migration job and its settings as pre-upgrade hooks, no service account token, API_PORT owned by the chart, values as strings, images by digest"
    exit 1
fi
# the admin API: off the Ingress by default (a Service without a selector), on an Ingress of its own otherwise
out=$(helm template test aramid-explorer "${explorer[@]}" --set ingress.enabled=true --set ingress.host=e.example.com)
if [ "$(grep -c '^kind: Ingress' <<< "$out")" != 1 ] || ! grep -q 'name: test-aramid-explorer-admin-blocked$' <<< "$out" \
    || [ "$(awk '/^kind: Service/{s=1} /^---/{s=0} s && /^  selector:/' <<< "$out" | wc -l)" != 2 ]; then
    echo "::error::aramid-explorer: by default /api/admin must be routed to a Service without a selector, in the one Ingress"
    exit 1
fi
out=$(helm template test aramid-explorer "${explorer[@]}" --set ingress.enabled=true --set ingress.host=e.example.com --set ingress.admin.blocked=false)
if [ "$(grep -c '^kind: Ingress' <<< "$out")" != 2 ] || grep -q 'admin-blocked' <<< "$out" \
    || [ "$(grep -c 'secretName: "test-aramid-explorer-tls"' <<< "$out")" != 2 ]; then
    echo "::error::aramid-explorer: ingress.admin.blocked=false must give the admin API an Ingress of its own, with the same certificate"
    exit 1
fi
# the daemon gets the kill switch Secrets only when they are named, and never the whole Secret of the release
out=$(helm template test aramid-explorer "${explorer[@]}")
if grep -q 'KILL_SWITCH' <<< "$out" || [ "$(grep -c 'secretRef:' <<< "$out")" != 2 ]; then
    echo "::error::aramid-explorer: no kill switch variable unless its Secret is named; only the API and the migration job load the whole Secret"
    exit 1
fi
# the endpoint lists: single optional keys of the named Secret, in the API and the daemon only
if grep -q '_URLS' <<< "$out"; then
    echo "::error::aramid-explorer: no endpoint list variable unless endpointsSecret is named"
    exit 1
fi
out=$(helm template test aramid-explorer "${explorer[@]}" --set endpointsSecret=endpoints)
if [ "$(grep -c '^ *- name: [A-Z]*_\(INDEXER\|RPC\)_URLS$' <<< "$out")" != 10 ] || [ "$(grep -A5 '^ *- name: [A-Z]*_\(INDEXER\|RPC\)_URLS$' <<< "$out" | grep -c 'optional: true')" != 10 ] \
    || [ "$(grep -c '^ *name: "endpoints"$' <<< "$out")" != 10 ] || [ "$(grep -c 'secretRef:' <<< "$out")" != 2 ]; then
    echo "::error::aramid-explorer: endpointsSecret must give the API and the daemon the five optional endpoint lists, key by key"
    exit 1
fi
for template in api daemon; do
    out=$(helm template test aramid-explorer "${explorer[@]}" --set endpointsSecret=endpoints -s "templates/$template.yaml")
    if [ "$(grep -c '^ *- name: [A-Z]*_\(INDEXER\|RPC\)_URLS$' <<< "$out")" != 5 ]; then
        echo "::error::aramid-explorer: templates/$template.yaml must carry the five endpoint lists"
        exit 1
    fi
done
echo "all renders as expected"
