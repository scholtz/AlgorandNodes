#!/bin/bash
# Brings the aramid-indexer helm chart in sync with the images: the indexer image of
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

exists() {
    curl -sf "https://hub.docker.com/v2/repositories/scholtz2/$1/tags/$2" > /dev/null
}

git -C $mainDir pull || { echo "git pull failed"; exit 1; }
cd $baseHelm/aramid-indexer || exit 1

exists aramid-indexer "v${newv}-stable" || { echo "scholtz2/aramid-indexer:v${newv}-stable does not exist yet, build it first"; exit 1; }
exists aramid-algo-follow-node "v${relayVersion}-stable" || { echo "scholtz2/aramid-algo-follow-node:v${relayVersion}-stable does not exist yet"; exit 1; }
if [ "$conduitVersion" != "" ]; then
    exists aramid-conduit "${conduitVersion}-stable" || { echo "scholtz2/aramid-conduit:${conduitVersion}-stable does not exist yet, build it first"; exit 1; }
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
setTag "^deploymentFollowerNode:" "^## @section Deployment for conduit" "v${relayVersion}-stable"
setTag "^deploymentIndexer:" "^## @section Ingress" "v${newv}-stable"
if [ "$conduitVersion" != "" ]; then
    setTag "^deploymentConduit:" "^## @section Deployment for indexer" "${conduitVersion}-stable"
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
git push || { echo "git push failed"; exit 1; }
