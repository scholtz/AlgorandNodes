#!/bin/bash
# Brings the aramid-indexer helm chart in sync with the images (tag and digest): the indexer image of
# docker/current-indexer-version.txt, the follower node image of docker/current-relay-version.txt
# and, when CONDUIT_VERSION is set (e.g. v1.11.1), that conduit image. Every image must exist on
# Docker Hub. Runs in the "Release aramid indexer" workflow after the images were pushed
# (docker/indexer/aramidmain/build-ci-images.sh), and can be run by hand in any checkout with
# push access.
# Only commits the chart sources; the workflow then publishes the chart (helm/publish.sh). By hand,
# the push to main starts the "Helm charts" workflow, which does the same.
# values.schema.json defaults are documentation only and are not regenerated here (see helm/reindex.sh).

mainDir=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
baseHelm=$mainDir/helm
produce=$(cat $mainDir/docker/current-indexer-version.txt)
newv=${produce#v}
relayVersion=$(cat $mainDir/docker/current-relay-version.txt)
conduitVersion=${CONDUIT_VERSION:-}

if [ "$produce" == "" ] || [ "$relayVersion" == "" ]; then
    echo "failed to read current versions";
    exit 1;
fi
if [ "$conduitVersion" != "" ] && ! [[ "$conduitVersion" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "invalid CONDUIT_VERSION: '$conduitVersion'";
    exit 1;
fi

# digest of scholtz2/$1:$2 in the registry; empty when the tag does not exist
digestOf() {
    local token
    token=$(curl -sf "https://auth.docker.io/token?service=registry.docker.io&scope=repository:scholtz2/$1:pull" | jq -r .token) || return 0
    curl -sfI -H "Authorization: Bearer $token" \
        -H "Accept: application/vnd.oci.image.index.v1+json,application/vnd.docker.distribution.manifest.list.v2+json,application/vnd.docker.distribution.manifest.v2+json,application/vnd.oci.image.manifest.v1+json" \
        "https://registry-1.docker.io/v2/scholtz2/$1/manifests/$2" | tr -d '\r' | awk 'tolower($1) == "docker-content-digest:" { print $2 }'
}

git -C $mainDir pull || { echo "git pull failed"; exit 1; }
cd $baseHelm/aramid-indexer || exit 1

# The chart names each image by tag and digest: a tag can be pushed again (a new Aramid
# consensus file), and with the pull policy IfNotPresent a server keeps the image it has. A new
# digest changes the chart, which is then published again.
indexerDigest=$(digestOf aramid-indexer "v${newv}-stable")
[ "$indexerDigest" != "" ] || { echo "scholtz2/aramid-indexer:v${newv}-stable does not exist yet, build it first"; exit 1; }
followerDigest=$(digestOf aramid-algo-follow-node "v${relayVersion}-stable")
[ "$followerDigest" != "" ] || { echo "scholtz2/aramid-algo-follow-node:v${relayVersion}-stable does not exist yet"; exit 1; }
if [ "$conduitVersion" != "" ]; then
    conduitDigest=$(digestOf aramid-conduit "${conduitVersion}-stable")
    [ "$conduitDigest" != "" ] || { echo "scholtz2/aramid-conduit:${conduitVersion}-stable does not exist yet, build it first"; exit 1; }
fi

# sets the first image tag between two lines of values.yaml: $1 = start, $2 = end, $3 = tag
setTag() {
    sed -i "/$1/,/$2/ s~^  tag: \".*\"~  tag: \"$3\"~" values.yaml
    if [ "$(sed -n "/$1/,/$2/p" values.yaml | grep -c "^  tag: \"$3\"")" != "1" ]; then
        echo "the tag after '$1' was not set to $3 in values.yaml"
        git checkout -- values.yaml
        exit 1
    fi
}
setTag "^deploymentFollowerNode:" "^## @section Deployment for conduit" "v${relayVersion}-stable@${followerDigest}"
setTag "^deploymentIndexer:" "^## @section Ingress" "v${newv}-stable@${indexerDigest}"
if [ "$conduitVersion" != "" ]; then
    setTag "^deploymentConduit:" "^## @section Deployment for indexer" "${conduitVersion}-stable@${conduitDigest}"
fi
# chart version is always the indexer version
sed -i "s~^version: .*~version: ${newv}~" Chart.yaml
sed -i "s~^appVersion: .*~appVersion: '${newv}'~" Chart.yaml

cd $mainDir || exit 1
if [ "$(git status --porcelain -- helm/aramid-indexer)" == "" ]; then
    # nothing changed; only retry a push which may have failed earlier
    if [ "$(git log --oneline @{u}.. 2>/dev/null)" != "" ]; then
        git push || { echo "git push failed"; exit 1; }
    fi
    echo "aramid-indexer chart already up to date";
    exit 0;
fi
git add helm/aramid-indexer
git commit -m "cicd update aramid-indexer chart to ${newv}" || exit 1
# another release may have pushed to main meantime (this commit touches only helm/aramid-indexer)
for attempt in 1 2 3; do
    if git push; then
        exit 0
    fi
    echo "git push failed (attempt $attempt), rebasing"
    git pull --rebase || { echo "git pull --rebase failed"; exit 1; }
done
echo "git push failed";
exit 1
