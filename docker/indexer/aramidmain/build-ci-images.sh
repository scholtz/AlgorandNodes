#!/bin/bash
# Builds scholtz2/aramid-indexer and scholtz2/aramid-conduit from the official algorand/indexer
# and algorand/conduit releases, with the patches of ci/ (consensus.json in the data directory
# adds the Aramid protocols), checks them and pushes them.
# Runs in the "Release aramid indexer" workflow (.github/workflows/release-aramid-indexer.yml).
#
# The consensus and genesis files come from the Aramid node image context
# (docker/algod-relay/aramidmain/context-aramid), so the indexer knows the same protocols as the
# node it follows.
#
# Environment:
#   INDEXER_VERSION  indexer release tag, e.g. v3.11.2; default: docker/current-indexer-version.txt
#   CONDUIT_VERSION  conduit release tag, e.g. v1.11.1; default: the newest conduit release that
#                    builds on the same indexer minor version (its postgresql exporter writes the
#                    database the indexer API reads, so the schema versions must match)
#   DRY_RUN          1 = build and check the images, push nothing
#   GITHUB_TOKEN     optional, for the GitHub API
# Writes the pushed image names with their digests to $GITHUB_STEP_SUMMARY when it is set.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
dockerDir=$(cd "$here/../.." && pwd)
nodeContext="$dockerDir/algod-relay/aramidmain/context-aramid"
consensus="$nodeContext/consensus.json"
genesis="$nodeContext/genesis/aramidmain/genesis.json"

api() {
    if [ "${GITHUB_TOKEN:-}" != "" ]; then
        curl -sfL -H "Authorization: Bearer $GITHUB_TOKEN" "https://api.github.com/$1"
    else
        curl -sfL "https://api.github.com/$1"
    fi
}

indexerVersion=${INDEXER_VERSION:-$(cat "$dockerDir/current-indexer-version.txt")}
conduitVersion=${CONDUIT_VERSION:-}

minor() { sed -nE 's/^v?([0-9]+\.[0-9]+)\..*/\1/p' <<< "$1"; }
# the indexer minor version a conduit release builds on (its go.mod)
conduitIndexerMinor() {
    local mod
    mod=$(curl -sfL "https://raw.githubusercontent.com/algorand/conduit/$1/go.mod") || return 1
    minor "$(awk '$1 == "github.com/algorand/indexer/v3" { print $2 }' <<< "$mod")"
}
indexerMinor=$(minor "$indexerVersion")
if [ "$conduitVersion" == "" ]; then
    # newest version first (the API lists by creation date: a backport can come after a newer
    # release); a go.mod that cannot be read stops the build instead of choosing an older one
    releases=$(api "repos/algorand/conduit/releases?per_page=30") || { echo "cannot list the conduit releases"; exit 1; }
    for tag in $(jq -r '.[] | select((.draft or .prerelease) | not) | .tag_name' <<< "$releases" | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | sort -V -r); do
        if ! tagMinor=$(conduitIndexerMinor "$tag"); then
            echo "cannot read go.mod of conduit $tag"
            exit 1
        fi
        if [ "$tagMinor" == "$indexerMinor" ]; then
            conduitVersion=$tag
            break
        fi
    done
    if [ "$conduitVersion" == "" ]; then
        echo "no conduit release builds on indexer $indexerMinor: wait for one, or name one in CONDUIT_VERSION after checking that its database schema matches"
        exit 1
    fi
else
    tagMinor=$(conduitIndexerMinor "$conduitVersion") || { echo "cannot read go.mod of conduit $conduitVersion"; exit 1; }
    if [ "$tagMinor" != "$indexerMinor" ]; then
        echo "conduit $conduitVersion builds on indexer $tagMinor, not on $indexerMinor ($indexerVersion)"
        exit 1
    fi
fi
echo "indexer $indexerVersion, conduit $conduitVersion (builds on indexer $indexerMinor)"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# Builds one image: $1 = repository name at algorand and binary, $2 = release tag, $3 = image
build() {
    local repo=$1 tag=$2 image=$3
    if ! [[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        echo "invalid $repo version: '$tag'"
        exit 1
    fi
    # an official, published release only
    local release
    release=$(api "repos/algorand/$repo/releases/tags/$tag") || { echo "$repo $tag is no release of algorand/$repo"; exit 1; }
    if [ "$(echo "$release" | jq -r '.prerelease or .draft')" != "false" ]; then
        echo "$repo $tag is a draft or a pre-release"
        exit 1
    fi

    local dir="$work/$repo"
    mkdir -p "$dir/context/genesis/aramidmain"
    git clone -q --depth 1 --branch "$tag" "https://github.com/algorand/$repo.git" "$dir/src"
    local hash
    hash=$(git -C "$dir/src" rev-parse HEAD)
    # stops the build when the patch does not fit the release any more: renew it then
    git -C "$dir/src" apply --verbose "$here/ci/$repo-consensus.patch"
    rm -rf "$dir/src/.git"

    local goVersion
    goVersion=$(awk '$1 == "toolchain" { sub(/^go/, "", $2); print $2 }' "$dir/src/go.mod")
    if [ "$goVersion" == "" ]; then
        goVersion=$(awk '$1 == "go" { print $2 }' "$dir/src/go.mod")
    fi

    cp "$here/context-$repo/run.sh" "$dir/context/run.sh"
    cp "$consensus" "$dir/context/consensus.json"
    cp "$genesis" "$dir/context/genesis/aramidmain/genesis.json"

    echo "building $image from algorand/$repo $tag ($hash) with Go $goVersion"
    docker build --pull -t "$image" -f "$here/ci/$repo.dockerfile" \
        --build-arg "GO_VERSION=$goVersion" --build-arg "VERSION=${tag#v}-aramid" \
        --build-arg "HASH=$hash" --build-arg "SHORT_HASH=${hash:0:8}" "$dir"
}

# Starts the binary of $1 far enough to load the consensus file and checks what it loaded:
# every Aramid protocol of the file must come on top of the built-in ones.
check() {
    local image=$1 start=$2
    if ! docker run --rm --entrypoint cat "$image" consensus.json | cmp - "$consensus"; then
        echo "consensus.json in $image is not the file of this checkout"
        exit 1
    fi
    local aramid
    aramid=$(jq '[keys[] | select(startswith("aramidmain-"))] | length' "$consensus")
    local log
    log=$(docker run --rm --entrypoint /bin/bash "$image" -c "cp consensus.json data/ && timeout 30 $start" 2>&1 || true)
    local line
    line=$(echo "$log" | grep -o 'consensus protocols loaded from [^"]*: [0-9]* protocols, [0-9]* built in' | head -1 || true)
    if [ "$line" == "" ]; then
        echo "$image did not load its consensus file:"
        echo "$log" | tail -20
        exit 1
    fi
    local total builtIn
    total=$(echo "$line" | sed -E 's/.*: ([0-9]+) protocols, ([0-9]+) built in/\1/')
    builtIn=$(echo "$line" | sed -E 's/.*: ([0-9]+) protocols, ([0-9]+) built in/\2/')
    if [ $((total - builtIn)) -ne "$aramid" ]; then
        echo "$image: $line, expected $aramid Aramid protocols on top"
        exit 1
    fi
    echo "$image: $line"
}

indexerImage="scholtz2/aramid-indexer:${indexerVersion}-stable"
conduitImage="scholtz2/aramid-conduit:${conduitVersion}-stable"

build indexer "$indexerVersion" "$indexerImage"
build conduit "$conduitVersion" "$conduitImage"

# the indexer reads the file before it connects to the database, which is not there
check "$indexerImage" "algorand-indexer daemon --postgres 'host=127.0.0.1 port=1 user=none dbname=none sslmode=disable'"
# conduit reads it before its plugins start; the importer then finds no algod
cat > "$work/conduit.yml" <<'YAML'
log-level: INFO
importer:
  name: algod
  config:
    mode: follower
    netaddr: "http://127.0.0.1:1"
    token: ""
processors: []
exporter:
  name: noop
  config: {}
YAML
check "$conduitImage" "printf '%s' '$(base64 -w0 "$work/conduit.yml")' | base64 -d > data/conduit.yml && conduit -d data"

if [ "${DRY_RUN:-}" == "1" ]; then
    echo "DRY RUN: images were built and checked, nothing is pushed"
    exit 0
fi

for image in "$indexerImage" "$conduitImage"; do
    docker push "$image"
    digest=$(docker inspect --format '{{index .RepoDigests 0}}' "$image")
    echo "pushed $image as $digest"
    if [ "${GITHUB_STEP_SUMMARY:-}" != "" ]; then
        echo "- \`$image\` is \`$digest\`" >> "$GITHUB_STEP_SUMMARY"
    fi
done

if [ "${GITHUB_OUTPUT:-}" != "" ]; then
    echo "conduit_version=$conduitVersion" >> "$GITHUB_OUTPUT"
fi
