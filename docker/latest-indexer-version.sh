#!/bin/bash
# Prints the tag of the latest stable algorand/indexer release on GitHub (for example v3.11.1).
# Pre-releases are ignored. Used by update-indexer-generic.sh and by the "Check for updates"
# GitHub Actions workflow. GITHUB_TOKEN is optional and only raises the API rate limit.
set -o pipefail

auth=()
if [ "$GITHUB_TOKEN" != "" ]; then
    auth=(-H "Authorization: Bearer $GITHUB_TOKEN")
fi
tag=$(curl -fsS --retry 3 --retry-delay 5 "${auth[@]}" https://api.github.com/repos/algorand/indexer/releases/latest | jq -r '.tag_name // empty')

if ! [[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "failed to fetch latest indexer version (got '$tag')" >&2
    exit 1
fi
echo "$tag"
