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
echo "all renders as expected"
