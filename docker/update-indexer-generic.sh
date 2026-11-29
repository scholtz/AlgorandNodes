#!/bin/bash
# Releases a new algorand/indexer version: builds and pushes the indexer image, bumps the
# kubernetes manifest and the voimain-indexer / algorand-indexer helm charts and commits the result.
# Runs in the "Release indexer" GitHub Actions workflow (.github/workflows/release-indexer.yml).
#
# Environment:
#   PRODUCE  version tag to release (with the leading v); default: latest stable algorand/indexer
#            release (docker/latest-indexer-version.sh)
#   DRY_RUN  1 = build the image but do not push the image or commits
#   FORCE    1 = run even when PRODUCE equals the current version (rebuild, charts are not bumped)
#
# The helm charts are packaged and published to the gh-pages branch by helm/publish.sh afterwards.

baseDir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
mainDir=$(cd "$baseDir/.." && pwd)
baseHelm="$mainDir/helm"

produce=$PRODUCE
if [ "$produce" == "" ]; then
    produce=$(bash "$baseDir/latest-indexer-version.sh") || exit 1
fi
if ! [[ "$produce" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "invalid version to produce: '$produce'";
	exit 1;
fi

currentFile="$baseDir/current-indexer-version.txt"
base=$(cat "$currentFile")

if [ "$base" == "" ]; then
    echo "failed to fetch base version";
	exit 1;
fi

date
START=$(date +%s);

echo "base $base produce $produce"
if [ "$base" == "$produce" ] && [ "$FORCE" != "1" ]; then
    echo "nothing to do";
	exit 0;
fi

if [ "$DRY_RUN" == "1" ]; then
    echo "DRY RUN: the image is built but nothing is pushed"
    # exported so that the versioned build script started below inherits it
    docker() {
        if [ "$1" == "push" ]; then
            echo "[dry-run] skipping docker $*"
        else
            command docker "$@"
        fi
    }
    export -f docker
    git() {
        if [ "$1" == "push" ] || [ "$1" == "commit" ] || [ "$1" == "pull" ]; then
            echo "[dry-run] skipping git $*"
        else
            command git "$@"
        fi
    }
fi

cd $baseDir
git pull || error_code=$?
error_code_int=$(($error_code + 0))
if [ $error_code_int -ne 0 ]; then
    echo "git pull failed";
	exit 1;
fi

cd $mainDir/docker/indexer/mainnet

f1base="compose-indexer-${base}.sh"
f1="compose-indexer-${produce}.sh"
if [ ! -f "$f1" ]; then
    cp $f1base $f1
    sed -i "s~$base~$produce~g" $f1
fi
echo "Processing ${f1}"
bash $f1 || error_code=$?
error_code_int=$(($error_code + 0))
if [ $error_code_int -ne 0 ]; then
    echo "$f1 failed";
	exit 1;
fi


cd $mainDir/kubernetes/indexer/mainnet-indexer/de-1-mainnet-indexer
f1=deployment.yaml
sed -i "s~$base~$produce~g" $f1


################### HELM CHARTS (voimain-indexer, algorand-indexer; aramid-indexer is handled by update-aramid-indexer-chart.sh)
# chart version and appVersion follow the indexer version, the indexer image tag is bumped
# and the follower node image tag follows the current relay/node version
relayVersion=$(cat $baseDir/current-relay-version.txt)
if [ "$relayVersion" == "" ]; then
    echo "failed to read current relay version";
    exit 1;
fi
charts="voimain-indexer algorand-indexer"
if [ "$base" == "$produce" ]; then
    # forced rebuild of the same version: the charts are already at this version
    charts=""
fi
for chart in $charts; do
    cd $baseHelm/$chart || exit 1
    # chart version follows the indexer version but must always increase, also after hand-bumped chart-only fixes
    cur=$(awk '/^version:/{print $2}' Chart.yaml)
    newv=${produce#v}
    top=$(printf '%s
%s
' "$cur" "$newv" | sort -V | tail -1)
    if [ "$top" == "$newv" ] && [ "$cur" != "$newv" ]; then
        chartVersion=$newv
    else
        chartVersion="${cur%.*}.$((${cur##*.}+1))"
    fi
    sed -i "s~^version: .*~version: ${chartVersion}~" Chart.yaml
    sed -i "s~^appVersion: .*~appVersion: '${produce#v}'~" Chart.yaml
    sed -i "s~$base~$produce~g" values.yaml
    sed -i "/^deploymentFollowerNode:/,/^## @section Deployment for conduit/ s~tag: \"\(v\?\)[0-9][0-9.]*-stable\"~tag: \"\1${relayVersion}-stable\"~" values.yaml
done

# packaging and publishing of the charts is done by helm/publish.sh (gh-pages branch)

echo $produce > $currentFile

cd $mainDir/

git add .
git commit -m "cicd update indexer from ${base} to ${produce}"
error_code=0
git pull --rebase || error_code=$?
git push  || error_code=$?
error_code_int=$(($error_code + 0))
if [ $error_code_int -ne 0 ]; then
    echo "git push failed";
	exit 1;
fi

END=$(date +%s);

echo $((END-START)) | awk '{print int($1/60)":"int($1%60)}'


date