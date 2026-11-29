#!/bin/bash
# Releases a new algod (relay / participation / follow node) version: builds and pushes the images,
# bumps the kubernetes manifests and the node helm charts and commits the result.
# Runs in the "Release relay" GitHub Actions workflow (.github/workflows/release-relay.yml).
#
# Environment:
#   PRODUCE  version to release; default: latest algorand/stable tag (docker/latest-relay-version.sh)
#   KMD_DIR  checkout of scholtz/AlgorandKMDServer; default: next to this repository
#   DRY_RUN  1 = build the images but do not push images or commits
#   FORCE    1 = run even when PRODUCE equals the current version (rebuild)
#
# The helm charts are packaged and published to the gh-pages branch by helm/publish.sh afterwards.

baseDir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
mainDir=$(cd "$baseDir/.." && pwd)
baseKMD=${KMD_DIR:-$mainDir/../AlgorandKMDServer}
baseK8S="$mainDir/kubernetes"
baseHelm="$mainDir/helm"

produce=$PRODUCE
if [ "$produce" == "" ]; then
    produce=$(bash "$baseDir/latest-relay-version.sh") || exit 1
fi
if ! [[ "$produce" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "invalid version to produce: '$produce'";
	exit 1;
fi

currentFile="$baseDir/current-relay-version.txt"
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

if [ ! -d "$baseKMD/docker" ]; then
    echo "AlgorandKMDServer checkout not found at $baseKMD (set KMD_DIR)";
	exit 1;
fi

if [ "$DRY_RUN" == "1" ]; then
    echo "DRY RUN: images are built but nothing is pushed"
    # exported so that the versioned build scripts started below inherit it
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

cd $baseDir/algod-relay/mainnet

f1base="compose-relaynode-official-${base}-stable.sh"
f1="compose-relaynode-official-${produce}-stable.sh"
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

cd $baseDir/algod-relay/aramidmain
echo "docker/algod-relay/aramidmain"

f1base="aramid-from-official-${base}-stable.sh"
f1="aramid-from-official-${produce}-stable.sh"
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

cd $baseDir/algod-relay/voimain
echo "docker/algod-relay/voimain"
f1base="compose-relaynode-official-${base}-stable-voimain.sh"
f1="compose-relaynode-official-${produce}-stable-voimain.sh"
if [ ! -f "$f1" ]; then
    echo "copy $f1base to $f1"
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

cd $baseDir/algod-relay/testnet

f1base="compose-relaynode-official-${base}-stable-testnet.sh"
f1="compose-relaynode-official-${produce}-stable-testnet.sh"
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

cd $baseDir/algod-participation/mainnet
echo "docker/algod-participation/mainnet"

f1base="compose-kmd-official-${base}-stable.sh"
f1="compose-kmd-official-${produce}-stable.sh"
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

cd $baseKMD/
echo "AlgorandKMDServer"

git pull || error_code=$?
error_code_int=$(($error_code + 0))
if [ $error_code_int -ne 0 ]; then
    echo "git pull failed";
	exit 1;
fi

cd $baseKMD/docker/mainnet
echo "AlgorandKMDServer/docker/mainnet"

f1base="compose-algorand-kmd-mainnet-extended-${base}.sh"
f1="compose-algorand-kmd-mainnet-extended-${produce}.sh"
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

cd $baseKMD/docker/voimain
echo "AlgorandKMDServer/docker/voimain"

f1base="compose-algorand-participation-voimain-extended-${base}.sh"
f1="compose-algorand-participation-voimain-extended-${produce}.sh"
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


cd $baseKMD/docker/aramidmain
echo "AlgorandKMDServer/docker/aramidmain"

f1base="compose-algorand-participation-aramidmain-extended-${base}.sh"
f1="compose-algorand-participation-aramidmain-extended-${produce}.sh"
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


cd $baseDir/algod-follow/aramidmain
echo "AlgorandNodes/docker/algod-follow/aramidmain"

f1base="aramid-follow-node-${base}-stable.sh"
f1="aramid-follow-node-${produce}-stable.sh"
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

cd $baseDir/algod-follow/voimain
echo "AlgorandNodes/docker/algod-follow/voimain"

f1base="voimain-follow-node-${base}-stable.sh"
f1="voimain-follow-node-${produce}-stable.sh"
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

cd $baseKMD/

git add .
git commit -m "cicd update from ${base} to ${produce}"
git push  || error_code=$?
error_code_int=$(($error_code + 0))
if [ $error_code_int -ne 0 ]; then
    echo "git push failed";
	exit 1;
fi

# cd $baseDir/algod-participation/sandbox
# echo "docker/algod-participation/sandbox"

# f1=compose-participation-sandbox-night-build.dockerfile
# sed -i "s~$base~$produce~g" $f1


# f1base="compose-participation-sandbox-${base}-stable.sh"
# f1="compose-participation-sandbox-${produce}-stable.sh"
# if [ ! -f "$f1" ]; then
#     cp $f1base $f1
#     sed -i "s~$base~$produce~g" $f1
# fi

# echo "Processing ${f1}"
# bash $f1 || error_code=$?
# error_code_int=$(($error_code + 0))
# if [ $error_code_int -ne 0 ]; then
#     echo "$f1 failed";
# 	exit 1;
# fi

cd $baseK8S/algod-relay/mainnet-relay/fi-1-mainnet-relay
f1=h2-deployment.yaml
sed -i "s~$base~$produce~g" $f1

f1=h1-deployment.yaml
sed -i "s~$base~$produce~g" $f1

f1=s3-k1-fi-deployment.yaml
sed -i "s~$base~$produce~g" $f1


cd $baseK8S/algod-relay/mainnet-relay/de-1-mainnet-relay
f1=g2-deployment.yaml
sed -i "s~$base~$produce~g" $f1

f1=g1-deployment.yaml
sed -i "s~$base~$produce~g" $f1

f1=g3-deployment.yaml
sed -i "s~$base~$produce~g" $f1

cd $baseK8S/algod-relay/mainnet-relay/in-1-mainnet-relay
f1=h2-deployment.yaml
sed -i "s~$base~$produce~g" $f1

f1=h1-deployment.yaml
sed -i "s~$base~$produce~g" $f1

f1=h3-deployment.yaml
sed -i "s~$base~$produce~g" $f1

cd $baseK8S/algod-relay/mainnet-relay/in-2-mainnet-relay
f1=h4-deployment.yaml
sed -i "s~$base~$produce~g" $f1

f1=h5-deployment.yaml
sed -i "s~$base~$produce~g" $f1

f1=h6-deployment.yaml
sed -i "s~$base~$produce~g" $f1

# cd $baseK8S/algod-relay/mainnet-relay/jp-1-mainnet-relay
# f1=statefulset.yaml
# sed -i "s~$base~$produce~g" $f1

cd $baseK8S/algod-relay/sandbox-relay
f1=sandbox.yaml
sed -i "s~$base~$produce~g" $f1
f1=participation-win-minikube.yaml
sed -i "s~$base~$produce~g" $f1

cd $baseK8S/algod-participation/mainnet-participation/fi-1-participation
f1=h2-deployment.yaml
sed -i "s~$base~$produce~g" $f1
f1=kmd-win-minikube.yaml
sed -i "s~$base~$produce~g" $f1

# cd $baseK8S/algod-participation/voimain-participation/fi-1-participation
# f1=deployment.yaml
# sed -i "s~$base~$produce~g" $f1

# cd $baseK8S/algod-participation/voimain-participation/de-1-participation
# f1=deployment.yaml
# sed -i "s~$base~$produce~g" $f1

# cd $baseK8S/algod-participation/voimain-participation/linode-generic
# f1=deployment.yaml
# sed -i "s~$base~$produce~g" $f1

cd $baseK8S/algod-participation/mainnet-participation/de-1-participation
f1=h2-deployment.yaml
sed -i "s~$base~$produce~g" $f1

################### VOIMAIN
cd $baseK8S/algod-relay/voimain-relay/de-1-voimain-relay
f1=s1-k1-de-deployment.yaml
sed -i "s~$base~$produce~g" $f1
f1=s2-k1-de-deployment.yaml
sed -i "s~$base~$produce~g" $f1
f1=s3-k1-de-deployment.yaml
sed -i "s~$base~$produce~g" $f1

cd $baseK8S/algod-relay/voimain-relay/fi-1-voimain-relay
f1=s1-k1-fi-deployment.yaml
sed -i "s~$base~$produce~g" $f1
f1=s2-k1-fi-deployment.yaml
sed -i "s~$base~$produce~g" $f1

cd $baseK8S/algod-relay/voimain-relay/in-1-voimain-relay
f1=h1-deployment.yaml
sed -i "s~$base~$produce~g" $f1

cd $baseK8S/algod-relay/testnet-relay/de-1-testnet-relay
f1=statefulset.yaml
sed -i "s~$base~$produce~g" $f1

# cd $baseK8S/algod-relay/mainnet-relay/jp-2-mainnet-relay
# f1=h1-deployment.yaml
# sed -i "s~$base~$produce~g" $f1

# f1=h2-deployment.yaml
# sed -i "s~$base~$produce~g" $f1


################### ARAMIDMAIN
cd $baseK8S/algod-relay/aramid-relay/fi-1-aramid-relay
f1=h1-deployment.yaml
sed -i "s~$base~$produce~g" $f1
f1=h2-deployment.yaml
sed -i "s~$base~$produce~g" $f1
f1=a1-deployment.yaml
sed -i "s~$base~$produce~g" $f1

cd $baseK8S/algod-relay/aramid-relay/de-1-aramid-relay
f1=h1-deployment.yaml
sed -i "s~$base~$produce~g" $f1
f1=h2-deployment.yaml
sed -i "s~$base~$produce~g" $f1
f1=h3-deployment.yaml
sed -i "s~$base~$produce~g" $f1

cd $baseK8S/algod-relay/aramid-relay/linode-example

f1=statefulset.yaml
sed -i "s~$base~$produce~g" $f1

cd $baseK8S/algod-relay/aramid-relay/aws
f1=deployment.yaml
sed -i "s~$base~$produce~g" $f1

cd $baseK8S/algod-participation/aramid-participation/de-1-participation
f1=deployment.yaml
sed -i "s~$base~$produce~g" $f1
cd $baseK8S/algod-participation/aramid-participation/fi-1-participation
f1=deployment.yaml
sed -i "s~$base~$produce~g" $f1

################### HELM CHARTS
cd $baseHelm/aramid-relay
f1=Chart.yaml
sed -i "s~$base~$produce~g" $f1
f1=values.yaml
sed -i "s~$base~$produce~g" $f1

cd $baseHelm/aramid-participation
f1=Chart.yaml
sed -i "s~$base~$produce~g" $f1
f1=values.yaml
sed -i "s~$base~$produce~g" $f1


cd $baseHelm/voimain-participation
f1=Chart.yaml
sed -i "s~$base~$produce~g" $f1
f1=values.yaml
sed -i "s~$base~$produce~g" $f1

cd $baseHelm/algorand-participation
f1=Chart.yaml
sed -i "s~$base~$produce~g" $f1
f1=values.yaml
sed -i "s~$base~$produce~g" $f1

cd $baseHelm/algorand-relay
f1=Chart.yaml
sed -i "s~$base~$produce~g" $f1
f1=values.yaml
sed -i "s~$base~$produce~g" $f1

cd $baseHelm/voimain-relay
# chart version follows the node version but must always increase, also after hand-bumped chart-only fixes
cur=$(awk '/^version:/{print $2}' Chart.yaml)
top=$(printf '%s
%s
' "$cur" "$produce" | sort -V | tail -1)
if [ "$base" == "$produce" ]; then
    # forced rebuild of the same version: the chart is already at this version
    chartVersion=$cur
elif [ "$top" == "$produce" ] && [ "$cur" != "$produce" ]; then
    chartVersion=$produce
else
    chartVersion="${cur%.*}.$((${cur##*.}+1))"
fi
sed -i "s~^version: .*~version: ${chartVersion}~" Chart.yaml
sed -i "s~^appVersion: .*~appVersion: \"${produce}\"~" Chart.yaml
f1=values.yaml
sed -i "s~$base~$produce~g" $f1
sed -i "s~$base~$produce~g" values.schema.json

# packaging and publishing of the charts is done by helm/publish.sh (gh-pages branch)

################### FINISH
cd $baseDir

echo $produce > $currentFile

cd $mainDir

git add .
git commit -m "cicd update from ${base} to ${produce}"
git pull --rebase || error_code=$?
git push || error_code=$?
error_code_int=$(($error_code + 0))
if [ $error_code_int -ne 0 ]; then
    echo "git push failed";
	exit 1;
fi


END=$(date +%s);

echo $((END-START)) | awk '{print int($1/60)":"int($1%60)}'


date