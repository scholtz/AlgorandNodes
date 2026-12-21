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
lineage="$baseDir/algod-relay/aramidmain/consensus/lineage.json"

# A proposed Aramid version is made for one algod build and must not reach an older one: that
# build would count it as supported and run it with other rules after the upgrade. This happens
# when the proposal for a new algod is merged before the release of that algod went through.
python3 - "$lineage" "$consensus" "$ver" <<'PY'
import json
import sys

lineage = json.load(open(sys.argv[1]))["versions"]
protocols = json.load(open(sys.argv[2]))
current = tuple(int(part) for part in sys.argv[3].split("."))
for name in sorted(protocols):
    if not name.startswith("aramidmain-"):
        continue
    entry = lineage.get(name)
    if entry is None:
        sys.exit(f"{name} is in consensus.json but not in lineage.json")
    if entry.get("state") != "proposed":
        continue
    needs = entry.get("algod", "")
    try:
        needed = tuple(int(part) for part in needs.split("."))
    except ValueError:
        sys.exit(f"{name} is proposed, but lineage.json names no algod build for it: '{needs}'")
    if len(needed) != 3:
        sys.exit(f"{name} is proposed, but lineage.json names no algod build for it: '{needs}'")
    if needed > current:
        sys.exit(f"{name} is proposed for algod {needs}, the current version is {sys.argv[3]}: "
                 f"release algod {needs} first (Release relay), it builds the images with this file")
    print(f"{name}: proposed for algod {needs}, current version {sys.argv[3]}")
PY

# A proposed version that an image already distributed is final: nodes that keep the old image
# (pull policy IfNotPresent) and nodes that pull the new one would run two sets of rules under
# one name. Both published images of this tag are read; the tag exists, the release made it.
published=$(mktemp -d)
trap 'rm -rf "$published"' EXIT
n=0
for image in "$relay" "$follow"; do
    n=$((n + 1))
    docker pull "$image"
    docker run --rm --entrypoint cat "$image" consensus.json > "$published/$n.json"
done
python3 - "$lineage" "$consensus" "$published/1.json" "$published/2.json" <<'PY'
import json
import sys

lineage = json.load(open(sys.argv[1]))["versions"]
protocols = json.load(open(sys.argv[2]))
for path in sys.argv[3:]:
    old = json.load(open(path))
    for name, entry in sorted(lineage.items()):
        if entry.get("state") != "proposed" or name not in old:
            continue
        if old[name] != protocols.get(name):
            sys.exit(f"{name} is already in a published image of this tag with another definition: "
                     "a distributed proposal is not changed, propose the next version instead")
        print(f"{name}: already published with the same definition")
PY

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

# The tags moved: a node with the pull policy IfNotPresent that already has the tag keeps the
# old image. The digests name the new images whatever a server has cached.
for image in "$relay" "$follow"; do
    digest=$(docker inspect --format '{{index .RepoDigests 0}}' "$image")
    echo "pushed $image as $digest"
    if [ "${GITHUB_STEP_SUMMARY:-}" != "" ]; then
        echo "- \`$image\` is now \`$digest\`" >> "$GITHUB_STEP_SUMMARY"
    fi
done
