#!/bin/bash
# Prints the newest algod release published as algorand/stable on Docker Hub (for example 5.1.1).
# Used by update-relay-generic.sh and by the "Check for updates" GitHub Actions workflow.
set -o pipefail

tag=$(curl -fsS --retry 3 --retry-delay 5 "https://hub.docker.com/v2/repositories/algorand/stable/tags/?page_size=25&page=1" \
    | jq -r '.results[].name' | grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' | sort -V | tail -1)

if [ "$tag" == "" ]; then
    echo "failed to fetch latest algorand/stable version" >&2
    exit 1
fi
echo "$tag"
