# Algorand Nodes docker and kubernetes setups

## Relay node setup in Linode

https://github.com/scholtz/AlgorandNodes/blob/main/kubernetes/algod-relay/mainnet-relay/generic-linode/h1-deployment.yaml

## Sandbox in K8S

https://github.com/scholtz/AlgorandNodes/blob/main/kubernetes/algod-relay/sandbox-relay/sandbox.yaml

## Participation node with KMD proxy

https://github.com/scholtz/AlgorandNodes/tree/main/docker/algod-participation

# Helm repository

## Add helm repository

```
helm repo add biatec-repo https://scholtz.github.io/AlgorandNodes/helm/
helm repo update
```

## Aramid soldier

The [aramid-soldier chart](helm/aramid-soldier/README.md) runs one soldier of the Aramid bridge with its Redis: secrets, install, upgrades by image digest.

## Install algorand nodes

Check the example of [algorand relay installation using HELM charts](https://github.com/scholtz/AlgorandNodes/blob/main/kubernetes/algod-relay/mainnet-relay/de-4-mainnet-relay/install.sh)

## How the charts are published

The chart sources are in [helm/](helm/). Packaged charts and `index.yaml` are built by GitHub Actions and kept on the `gh-pages` branch. Chart versions always equal the algod or indexer version; a chart change pushed to `main` recreates the published package of the current version.

# Automated releases

GitHub Actions checks hourly for a new algod (`algorand/stable`) or `algorand/indexer` release. When one appears it builds and pushes the images, updates the Kubernetes manifests and Helm charts in this repository and publishes the charts. See the [Release relay](../../actions/workflows/release-relay.yml) and [Release indexer](../../actions/workflows/release-indexer.yml) workflows for the build history.
