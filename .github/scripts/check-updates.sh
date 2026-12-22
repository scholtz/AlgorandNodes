#!/bin/bash
# Compares the released versions (docker/current-*-version.txt) with the latest upstream versions
# and starts the release workflow for every component that has a new version.
# Runs hourly in .github/workflows/check-updates.yml. Requires gh, jq, GH_TOKEN and GH_REPO.
set -uo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/../../docker" || exit 1

maxAttempts=3
rc=0

# check <component> <current version file> <latest version script> <release workflow> <run title prefix>
check() {
    local component=$1 workflow=$4 title latest current runs active failures
    current=$(cat "$2")
    if ! latest=$(bash "$3"); then
        echo "::error::$component: failed to fetch the latest version"
        rc=1
        return
    fi
    if [ "$latest" == "$current" ]; then
        echo "$component: $current is up to date"
        return
    fi

    title="$5 $latest"
    if ! runs=$(gh run list --workflow "$workflow" --limit 30 --json displayTitle,status,conclusion); then
        echo "::error::$component: failed to list runs of $workflow"
        rc=1
        return
    fi
    active=$(jq '[.[] | select(.status != "completed")] | length' <<< "$runs")
    if [ "$active" -gt 0 ]; then
        echo "$component: $current -> $latest, a release run is already queued or in progress"
        return
    fi
    # The release workflows share the concurrency group "release", where a new run cancels a
    # pending one. Release indexer starts Release aramid indexer, which then waits there: start
    # nothing while it is pending or running.
    if ! active=$(gh run list --workflow release-aramid-indexer.yml --limit 10 --json status --jq '[.[] | select(.status != "completed")] | length'); then
        echo "::error::$component: failed to list runs of release-aramid-indexer.yml"
        rc=1
        return
    fi
    if [ "$active" -gt 0 ]; then
        echo "$component: $current -> $latest, waiting for a running Aramid indexer release"
        return
    fi
    failures=$(jq --arg t "$title" '[.[] | select(.displayTitle == $t and .conclusion == "failure")] | length' <<< "$runs")
    if [ "$failures" -ge $maxAttempts ]; then
        echo "::warning::$component: release of $latest failed $failures times and is not retried automatically. Fix the problem and start the '$workflow' workflow manually."
        return
    fi

    echo "$component: $current -> $latest, starting $workflow"
    if ! gh workflow run "$workflow" --ref main -f "version=$latest"; then
        echo "::error::$component: failed to start $workflow"
        rc=1
        return
    fi
    echo "Started **$title** ($current → $latest)" >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
}

check relay current-relay-version.txt latest-relay-version.sh release-relay.yml "Relay release"
check indexer current-indexer-version.txt latest-indexer-version.sh release-indexer.yml "Indexer release"

exit $rc
