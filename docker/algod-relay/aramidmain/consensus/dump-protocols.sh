#!/bin/bash
# Prints the built-in consensus protocols of an official algod release as JSON
# ("goal protocols"), the input of propose-consensus.py.
#
#   dump-protocols.sh <version> > protocols-<version>.json      (version as in 5.1.2)
#
# Downloads the release archive of algorand/go-algorand for linux-amd64 from GitHub, compares
# it with the SHA-256 of the release's hashes file and runs the goal binary of that archive.
# The comparison catches a broken download only: the hashes file comes from the same release,
# so the trust is in that release on GitHub (its signature is not verified here). Nothing is
# installed and no node is started. Needs curl, tar and sha256sum on Linux amd64.
set -euo pipefail

ver="${1:-}"
if ! [[ "$ver" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "usage: $0 <version, for example 5.1.2>" >&2
    exit 2
fi

archive="node_stable_linux-amd64_$ver.tar.gz"
url="https://github.com/algorand/go-algorand/releases/download/v$ver-stable"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

curl -fsSL --retry 3 --retry-delay 5 -o "$tmp/$archive" "$url/$archive"
curl -fsSL --retry 3 --retry-delay 5 -o "$tmp/hashes" "$url/hashes_stable_linux_amd64_$ver"

# the hashes file lists md5, sha256 and sha512 of every file: take the 64 character one
expected=$(awk -v f="$archive" '$2 == f && length($1) == 64 { print $1 }' "$tmp/hashes")
actual=$(sha256sum "$tmp/$archive" | awk '{ print $1 }')
if [ -z "$expected" ] || [ "$expected" != "$actual" ]; then
    echo "checksum of $archive does not match the release's hashes file" >&2
    exit 1
fi

tar -xzf "$tmp/$archive" -C "$tmp" bin/goal
"$tmp/bin/goal" protocols > "$tmp/protocols.json"
# a dump that is not a JSON object with protocols must not reach the generator
grep -q '"ApprovedUpgrades"' "$tmp/protocols.json"
cat "$tmp/protocols.json"
