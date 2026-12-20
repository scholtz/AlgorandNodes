#!/bin/bash
# Packages every chart in helm/ whose version is not published yet and publishes it to the
# gh-pages branch (served as https://scholtz.github.io/AlgorandNodes/helm/).
# Packaged charts (*.tgz) and index.yaml live only on gh-pages, never on main.
# Runs in GitHub Actions (helm-charts.yml, release-relay.yml, release-indexer.yml); it can also be
# run by hand from a checkout with push access. Requires helm and git.
#
# Usage: helm/publish.sh [--no-push]     --no-push = package and verify only, publish nothing
#
# Signing: when HELM_GPG_PRIVATE_KEY (ASCII armored private key, "gpg --armor --export-secret-keys")
# is set, new packages are signed and a .prov provenance file is published next to each .tgz.
# HELM_GPG_PASSPHRASE is needed only if the key has a passphrase. The key must be the one
# published in helm/pubkey.asc. All published charts must be signed: in GitHub Actions the script
# refuses to publish without HELM_GPG_PRIVATE_KEY (it is optional only with --no-push or locally).
#
# Chart versions always equal the algod / indexer version and are never bumped for chart-only
# changes. When the sources of a chart differ from its published package of the same version, the
# published package is deleted and recreated under the same version (its digest changes).
# Changes that are only in Chart.yaml are not detected; to recreate a package anyway (for example
# to sign it or to publish new Chart.yaml metadata), name the chart in REPUBLISH (space or comma
# separated chart names, or "all"); this is the "republish" input of the "Helm charts" workflow.

set -euo pipefail

push=1
if [ "${1:-}" == "--no-push" ]; then
    push=0
fi

republish=$(echo "${REPUBLISH:-}" | tr ',' ' ' | xargs)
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

# prepares the signing key; fills the signArgs array passed to "helm package"
signArgs=()
setup_signing() {
    if [ "${HELM_GPG_PRIVATE_KEY:-}" == "" ]; then
        if [ $push -eq 1 ] && [ "${GITHUB_ACTIONS:-}" == "true" ]; then
            echo "::error::HELM_GPG_PRIVATE_KEY secret is not set. All published charts must be signed."
            return 1
        fi
        echo "HELM_GPG_PRIVATE_KEY is not set, charts are not signed"
        return 0
    fi
    export GNUPGHOME="$tmp/gnupg"
    mkdir -m 700 "$GNUPGHOME"
    printf '%s\n' "$HELM_GPG_PRIVATE_KEY" | gpg --batch --quiet --import
    local fpr uid
    fpr=$(gpg --batch --list-secret-keys --with-colons | awk -F: '$1 == "fpr" {print $10; exit}')
    uid=$(gpg --batch --list-secret-keys --with-colons | awk -F: '$1 == "uid" {print $10; exit}')
    if [ "$fpr" == "" ] || [ "$uid" == "" ]; then
        echo "::error::HELM_GPG_PRIVATE_KEY does not contain a private key"
        return 1
    fi
    if ! gpg --batch --show-keys --with-colons "$repoDir/helm/pubkey.asc" | awk -F: '$1 == "fpr" {print $10}' | grep -qx "$fpr"; then
        echo "::error file=helm/pubkey.asc::The signing key $fpr ($uid) is not the key published in helm/pubkey.asc. Update helm/pubkey.asc (gpg --armor --export) or the HELM_GPG_PRIVATE_KEY secret."
        return 1
    fi
    # helm reads the legacy keyring format
    printf '%s' "${HELM_GPG_PASSPHRASE:-}" > "$tmp/passphrase"
    gpg --batch --quiet --pinentry-mode loopback --passphrase-file "$tmp/passphrase" --export-secret-keys "$fpr" > "$tmp/secring.gpg"
    gpg --batch --quiet --export "$fpr" > "$tmp/pubring.gpg"
    signArgs=(--sign --key "$uid" --keyring "$tmp/secring.gpg")
    if [ "${HELM_GPG_PASSPHRASE:-}" != "" ]; then
        signArgs+=(--passphrase-file "$tmp/passphrase")
    fi
    echo "charts are signed with $fpr ($uid)"
}

publish() {
    git -C "$repoDir" fetch -q --depth 1 origin "+refs/heads/$branch:refs/remotes/origin/$branch"
    git -C "$repoDir" worktree remove --force "$work" > /dev/null 2>&1 || true
    git -C "$repoDir" worktree add -q --detach "$work" "origin/$branch"
    mkdir -p "$work/helm"
    rm -rf "$tmp/add"
    mkdir -p "$tmp/add"

    local added="" name version pkg reason
    # charts whose published versions are never recreated (they change only with a new version)
    local immutableCharts="aramid-soldier aramid-bridge-web aramid-explorer"
    # a changed published version of such a chart fails the run, after the other charts were published
    local failed=0
    for chartFile in "$repoDir"/helm/*/Chart.yaml; do
        chartDir=$(dirname "$chartFile")
        name=$(awk '/^name:/{print $2}' "$chartFile")
        version=$(awk '/^version:/{print $2}' "$chartFile")
        pkg="$name-$version.tgz"
        if [ -f "$work/helm/$pkg" ]; then
            # already published: recreate it only when the sources changed or it is named in REPUBLISH
            rm -rf "$tmp/new" "$tmp/old"
            mkdir -p "$tmp/new" "$tmp/old"
            helm package "$chartDir" -d "$tmp/new" > /dev/null
            tar -xzf "$tmp/new/$pkg" -C "$tmp/new"
            tar -xzf "$work/helm/$pkg" -C "$tmp/old"
            # Chart.yaml is rewritten by helm when packaging, so it is not compared;
            # line endings are ignored because older packages were built on Windows
            # the soldier chart defines the pod that holds a soldier's keys, and operators pin its version; the deploy
            # pipelines of the bridge pin the versions of the web and explorer charts: a published
            # version never changes (AGENTS.md, "Chart version rule"); its sources and its chart metadata are always
            # compared, also when a republish is requested, and a change needs a new version
            if [[ " $immutableCharts " == *" $name "* ]]; then
                if ! diff -r -q --strip-trailing-cr -x Chart.yaml "$tmp/old/$name" "$tmp/new/$name" \
                    || ! diff -q <(helm show chart "$work/helm/$pkg") <(helm show chart "$tmp/new/$pkg") > /dev/null; then
                    echo "::error::$name: the sources differ from the published $pkg; published versions of $name are immutable, raise its version" >&2
                    failed=1
                elif [[ " $republish " == *" $name "* || "$republish" == "all" ]]; then
                    echo "$pkg is not recreated: published versions of $name are immutable"
                fi
                continue
            fi
            if [[ " $republish " == *" $name "* || "$republish" == "all" ]]; then
                reason="requested"
            elif ! diff -r -q --strip-trailing-cr -x Chart.yaml "$tmp/old/$name" "$tmp/new/$name"; then
                reason="chart sources changed"
            else
                continue
            fi
            helm package "$chartDir" -d "$tmp/add" "${signArgs[@]}" > /dev/null
            if [ ${#signArgs[@]} -gt 0 ]; then
                helm verify "$tmp/add/$pkg" --keyring "$tmp/pubring.gpg" > /dev/null
            else
                # the old signature would not match the new package
                rm -f "$work/helm/$pkg.prov"
            fi
            added="$added $name-$version(recreated)"
            echo "recreated $pkg ($reason)"
            continue
        fi
        helm package "$chartDir" -d "$tmp/add" "${signArgs[@]}" > /dev/null
        if [ ${#signArgs[@]} -gt 0 ]; then
            helm verify "$tmp/add/$pkg" --keyring "$tmp/pubring.gpg" > /dev/null
        fi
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
        mv "$tmp/add"/*.tgz* "$tmp/add/index.yaml" "$work/helm/"
    fi

    git -C "$work" add -A helm
    if git -C "$work" diff --cached --quiet; then
        echo "helm repository is up to date, nothing to publish"
        return $failed
    fi
    if [ $push -eq 0 ]; then
        echo "not publishing (--no-push):${added:- metadata only}"
        return $failed
    fi
    git -C "$work" commit -q -m "publish${added:- repository metadata}"
    git -C "$work" push -q origin "HEAD:refs/heads/$branch" || return 3
    echo "published:${added:- repository metadata}"
    if [ "${GITHUB_STEP_SUMMARY:-}" != "" ]; then
        echo "Published helm charts:${added:- repository metadata only}" >> "$GITHUB_STEP_SUMMARY"
    fi
    return $failed
}

setup_signing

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
