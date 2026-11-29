#!/bin/bash
# Packages every chart in helm/ whose version is not published yet and publishes it to the
# gh-pages branch (served as https://scholtz.github.io/AlgorandNodes/helm/).
# Packaged charts (*.tgz) and index.yaml live only on gh-pages, never on main.
# Runs in GitHub Actions (helm-charts.yml, release-relay.yml, release-indexer.yml); it can also be
# run by hand from a checkout with push access. Requires helm and git.
#
# Usage: helm/publish.sh [--no-push]     --no-push = package and verify only, publish nothing
#
# A published chart version is never overwritten. If the chart sources differ from the already
# published package of the same version the script fails: bump "version" in Chart.yaml.

set -euo pipefail

push=1
if [ "${1:-}" == "--no-push" ]; then
    push=0
fi

repoDir=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
url=https://scholtz.github.io/AlgorandNodes/helm/
branch=gh-pages
tmp=$(mktemp -d)
work="$tmp/pages"

cleanup() {
    git -C "$repoDir" worktree remove --force "$work" > /dev/null 2>&1 || true
    rm -rf "$tmp"
}
trap cleanup EXIT

publish() {
    git -C "$repoDir" fetch -q --depth 1 origin "+refs/heads/$branch:refs/remotes/origin/$branch"
    git -C "$repoDir" worktree remove --force "$work" > /dev/null 2>&1 || true
    git -C "$repoDir" worktree add -q --detach "$work" "origin/$branch"
    mkdir -p "$work/helm"
    rm -rf "$tmp/add"
    mkdir -p "$tmp/add"

    local failed=0 added="" name version pkg
    for chartFile in "$repoDir"/helm/*/Chart.yaml; do
        chartDir=$(dirname "$chartFile")
        name=$(awk '/^name:/{print $2}' "$chartFile")
        version=$(awk '/^version:/{print $2}' "$chartFile")
        pkg="$name-$version.tgz"
        if [ -f "$work/helm/$pkg" ]; then
            # already published: only verify that the sources still match the published package
            rm -rf "$tmp/new" "$tmp/old"
            mkdir -p "$tmp/new" "$tmp/old"
            helm package "$chartDir" -d "$tmp/new" > /dev/null
            tar -xzf "$tmp/new/$pkg" -C "$tmp/new"
            tar -xzf "$work/helm/$pkg" -C "$tmp/old"
            # Chart.yaml is rewritten by helm when packaging, so it is not compared;
            # line endings are ignored because older packages were built on Windows
            if ! diff -r -q --strip-trailing-cr -x Chart.yaml "$tmp/old/$name" "$tmp/new/$name"; then
                echo "::error file=helm/$name/Chart.yaml::$name $version is already published with different content. Bump version in helm/$name/Chart.yaml."
                failed=1
            fi
            continue
        fi
        helm package "$chartDir" -d "$tmp/add" > /dev/null
        added="$added $name-$version"
        echo "packaged $pkg"
    done

    # repository metadata is maintained on main
    cp "$repoDir/helm/artifacthub-repo.yml" "$repoDir/helm/pubkey.asc" "$work/helm/"

    if [ "$added" != "" ]; then
        # only the new packages are indexed and merged into the published index, so the
        # "created" timestamps and digests of the existing entries stay untouched
        if [ -f "$work/helm/index.yaml" ]; then
            helm repo index "$tmp/add" --merge "$work/helm/index.yaml" --url "$url"
        else
            helm repo index "$tmp/add" --url "$url"
        fi
        mv "$tmp/add"/*.tgz "$tmp/add/index.yaml" "$work/helm/"
    fi

    if [ $failed -ne 0 ]; then
        return 2
    fi

    git -C "$work" add -A helm
    if git -C "$work" diff --cached --quiet; then
        echo "helm repository is up to date, nothing to publish"
        return 0
    fi
    if [ $push -eq 0 ]; then
        echo "not publishing (--no-push):${added:- metadata only}"
        return 0
    fi
    git -C "$work" commit -q -m "publish${added:- repository metadata}"
    git -C "$work" push -q origin "HEAD:refs/heads/$branch" || return 3
    echo "published:${added:- repository metadata}"
    if [ "${GITHUB_STEP_SUMMARY:-}" != "" ]; then
        echo "Published helm charts:${added:- repository metadata only}" >> "$GITHUB_STEP_SUMMARY"
    fi
}

# the push is retried from a fresh copy of the branch when another run published in the meantime
for attempt in 1 2 3; do
    # subshell so that "set -e" stays in effect inside publish
    set +e
    (set -e; publish)
    rc=$?
    set -e
    if [ $rc -ne 3 ]; then
        exit $rc
    fi
    echo "push to $branch failed (attempt $attempt), retrying"
    sleep 5
done
exit 1
