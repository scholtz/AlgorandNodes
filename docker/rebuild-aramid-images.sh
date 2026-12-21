#!/bin/bash
# Builds the Aramid relay and follow node images of the current algod version
# (current-relay-version.txt) again and pushes them under the same tags. Used when the image
# context changed between two algod releases (a new context-aramid/consensus.json).
# Runs in the "Rebuild aramid node images" workflow (.github/workflows/rebuild-aramid.yml).
#
# The follow node image is built on the relay image, so the relay image is built first and
# pushed only after both images were built and checked: the file in each image must be the
# one of this checkout.
#
# Environment:
#   DRY_RUN  1 = build and check the images, push nothing
set -euo pipefail

baseDir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ver=$(cat "$baseDir/current-relay-version.txt")
if ! [[ "$ver" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "invalid current version: '$ver'"
    exit 1
fi
tag="v${ver}-stable"
relay="scholtz2/aramid-algo-node:$tag"
follow="scholtz2/aramid-algo-follow-node:$tag"
consensus="$baseDir/algod-relay/aramidmain/context-aramid/consensus.json"

# --pull: the mainnet relay image under the relay image as it is on Docker Hub now
docker build --pull -t "$relay" -f "$baseDir/algod-relay/aramidmain/compose-aramid.dockerfile" \
    --build-arg "ALGO_VER=${ver}-stable" "$baseDir/algod-relay/aramidmain/context-aramid/"
# no --pull: on the relay image built above, not on the one still on Docker Hub
docker build -t "$follow" -f "$baseDir/algod-follow/aramidmain/compose-aramid.dockerfile" \
    --build-arg "ALGO_VER=$tag" "$baseDir/algod-follow/aramidmain/context-aramid/"

for image in "$relay" "$follow"; do
    # run.sh copies consensus.json from the working directory of the image into the data directory
    if ! docker run --rm --entrypoint cat "$image" consensus.json | cmp - "$consensus"; then
        echo "consensus.json in $image is not the file of this checkout"
        exit 1
    fi
    echo "$image: consensus.json sha256 $(sha256sum "$consensus" | cut -d' ' -f1)"
done

if [ "${DRY_RUN:-}" == "1" ]; then
    echo "DRY RUN: images were built and checked, nothing is pushed"
    exit 0
fi

docker push "$relay"
docker push "$follow"
