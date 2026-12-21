# Aramid Explorer

Runs the explorer of the [Aramid bridge](https://github.com/AramidFinance/aramid-bridge) in Kubernetes: the API (which also serves the web interface), the daemon that follows the chains and matches the transfers, and their PostgreSQL.

Check out the source at [AlgorandNodes github repository](https://github.com/scholtz/AlgorandNodes/tree/main/helm/aramid-explorer). The explorer itself is documented in [projects/explorer](https://github.com/AramidFinance/aramid-bridge/tree/main/projects/explorer) of the bridge repository; its `README.md` names every setting.

## What the chart creates

| Object | Purpose |
|---|---|
| Deployment and Service `<release>-aramid-explorer-api` | the API and the web interface (port 8000, Service port 80), metrics on port 9100 of the pods |
| Deployment `<release>-aramid-explorer-daemon` | the daemon: one replica, the old pod stops before the new one starts |
| StatefulSet, headless Service and PersistentVolumeClaim `<release>-aramid-explorer-postgres` (claim `...-postgres-data`) | PostgreSQL (`postgres.enabled`). The claim is kept on `helm uninstall` |
| ConfigMap `<release>-aramid-explorer-config` | the settings of `config` as environment variables. A change restarts the API and the daemon |
| Job `<release>-aramid-explorer-migrate` | the database migration before every upgrade (`migration.enabled`) |
| Ingress `<release>-aramid-explorer`, Service `...-admin-blocked` | only with `ingress.enabled`; see "Admin API" |
| NetworkPolicies | see "Network policy" |

A release whose name contains `aramid-explorer` uses the release name alone as the prefix: release `aramid-explorer` creates `aramid-explorer-api`, `aramid-explorer-postgres` and so on.

Every pod runs as a non-root user without capabilities and without a service account token; the API, the daemon and the migration job have a read-only root file system.

The chart creates no Secret. You create it, so no password passes through a values file or the Helm release history.

## Secrets

The required one, named in `existingSecret`:

| Key | Content |
|---|---|
| `POSTGRES_DB`, `POSTGRES_USER`, `POSTGRES_PASSWORD` | database, user and password PostgreSQL is created with |
| `DATABASE_URL` | `postgresql+asyncpg://<user>:<password>@<release prefix>-postgres:5432/<database>`, the password URL-encoded |
| `ADMIN_API_KEY` | key of the admin API, at least 32 characters (`openssl rand -hex 32`) |
| `ALCHEMY_BASE_URL`, `ALCHEMY_ARBITRUM_URL` | optional: provider urls with their key. Without them the EVM refund scan of that chain is skipped |

```bash
kubectl -n aramid-web create secret generic aramid-explorer-secrets --from-env-file=explorer.env
```

Create it from a file on a machine you trust and delete the file afterwards. The API and the migration job get all keys; the daemon only `DATABASE_URL` and the provider urls; PostgreSQL only the three `POSTGRES_*` keys. PostgreSQL reads them only when it creates an empty data directory: changing the password later means changing it in the database too.

A second, optional Secret, named in `endpointsSecret`, holds the RPC and indexer endpoints when their urls carry an API key, or when a chain has several of them. Every key is optional. A list replaces the single url (`*_INDEXER_URL`, `*_RPC_URL`) and the fallbacks (`*_URL_FALLBACK`) of its chain, so name every endpoint to use in it, for the kill switch watchdog also one of a second provider. The five single urls of `config` are required settings of the explorer and stay there next to a list:

| Key | Content |
|---|---|
| `ALGORAND_INDEXER_URLS`, `VOI_INDEXER_URLS`, `ARAMID_INDEXER_URLS` | base urls of indexers with the full history, separated by commas; an API key can be part of the path, not a query |
| `BASE_RPC_URLS`, `ARBITRUM_RPC_URLS` | JSON-RPC urls, separated by commas |

The explorer checks that every endpoint serves the right chain, tracks its health and changes the active one every 10 minutes (an explorer image built before [aramid-bridge#467](https://github.com/AramidFinance/aramid-bridge/issues/467) was solved ignores the keys). The network policy of the daemon lets it reach https on port 443 only. The pods read the Secret when they start: after a change run `kubectl rollout restart` for the API and the daemon. They do not start with an entry that is not an http(s) url, or with an indexer url that has a query, and the migration job does not check the lists before an upgrade, so check a new list first. An http url or another port is accepted but out of reach of the daemon; a missing Secret or key is no error. After the start, `GET /api/rpc-status` (in images that know the lists) must show every endpoint as healthy.

The kill switch of the explorer (`killSwitch.mnemonicSecret`) signs real freezes of the bridge. Set it for production only, never for a stage release.

## Install

The chart is signed. Its published versions never change; every change of the chart is a new version. Install a version by number and verify its signature against the key of this repository (fingerprint `E6D15A976F5B000A8497C2CE59728E6A5703F520`):

```bash
helm repo add biatec-repo https://scholtz.github.io/AlgorandNodes/helm/
helm repo update

# the public key as a keyring helm reads; check the fingerprint it prints
curl -fsSL https://scholtz.github.io/AlgorandNodes/helm/pubkey.asc -o biatec-helm.asc
gpg --show-keys --with-fingerprint biatec-helm.asc
gpg --dearmor < biatec-helm.asc > biatec-helm.gpg

cat > aramid-explorer-values.yaml <<'EOF'
existingSecret: aramid-explorer-secrets
config:
  ENVIRONMENT: production
  CORS_ORIGINS: https://explorer.example.com
  # ... the other settings of the explorer
ingress:
  enabled: true
  className: nginx
  host: explorer.example.com
  annotations:
    cert-manager.io/cluster-issuer: letsencrypt
EOF

helm upgrade --install aramid-explorer biatec-repo/aramid-explorer --version 1.1.0 --verify --keyring biatec-helm.gpg \
  --namespace aramid-web --values aramid-explorer-values.yaml \
  --set api.image.digest=sha256:<digest of the API build> --set daemon.image.digest=sha256:<digest of the daemon build> \
  --wait --timeout 40m
```

The namespace and the Secret must exist. The images are chosen by digest only; the chart refuses a tag. Both digests are in the summary of the pipeline run that built them.

## Database migration

- **First install**: there is no database yet. PostgreSQL starts empty, the API and the daemon wait for it, and the daemon creates the schema when it starts. The API pods become ready after that.
- **First install on a database that holds data** (a moved volume with `postgres.persistence.volumeName` or `existingClaim`): no job runs here either, because the PostgreSQL of the release starts with the release. Install with the images that database was last migrated with, then upgrade to the new ones. With your own PostgreSQL (`postgres.enabled=false`) the job runs before the install too.
- **Every upgrade**: the job `<release prefix>-migrate` runs `python -m alembic upgrade head` with the new API image before anything else changes (a Helm `pre-upgrade` hook). The new API and daemon start only after it succeeded. When it fails, the upgrade fails, the old pods keep running and the job stays for its log: `kubectl -n <namespace> logs job/<release prefix>-migrate`.

Settings that are numbers may be written as numbers in `config`; they reach the pods as plain digits. Quote the CPU values of `resources` and `postgres.image.tag` in a values file (or use `--set-string`): the schema of the chart wants strings there.

The job waits up to five minutes for the PostgreSQL of the release. An upgrade that has to repair that PostgreSQL itself (a claim that never bound, a limit that is too low) cannot pass the job: run that one upgrade with `--no-hooks`.

Give `helm upgrade` a `--timeout` that is longer than `migration.activeDeadlineSeconds`. With `migration.enabled=false` no job runs and the daemon migrates when it starts, while the API pods may already serve the new code.

## PostgreSQL major version

The PostgreSQL image refuses to start on the data directory of an older major version, and the StatefulSet has one replica: changing `postgres.image.tag` to a new major version with a plain `helm upgrade` leaves the explorer without a database. Upgrade the data first (`docs/POSTGRES_UPGRADE.md` of the explorer), then change the tag. A new version of this chart that moves the default to a new major version says so in its notes.

## Admin API

The admin API (`/api/admin`) is protected by `ADMIN_API_KEY`. By default the chart keeps it off the Ingress in addition (`ingress.admin.blocked`): the path is routed to a Service that has no endpoints, so the ingress controller answers 503. That holds for ingress-nginx and for Cilium's ingress. A controller that leaves out a path whose Service has no endpoints sends the request to `/` instead, the API: Traefik does so unless `allowEmptyServices` is on. After the install, check that `https://<host>/api/admin/` answers 503. Reach the admin API from your machine:

```bash
kubectl -n aramid-web port-forward svc/aramid-explorer-api 8000:80
```

With `ingress.admin.blocked=false` the path gets an Ingress of its own, so that it can carry a restriction of your ingress controller in `ingress.admin.annotations`, for example `nginx.ingress.kubernetes.io/whitelist-source-range`. Without a restriction there, the admin API is open to the internet behind its key. This mode is made for ingress-nginx, which merges the two Ingresses of one host and applies the annotations to the longer path. Check with another controller that a request to `/api/admin` is really refused before you rely on it.

## Network policy

With `networkPolicy.enabled` the chart creates NetworkPolicies that select the pods of the release only (other workloads of the namespace are not touched):

- PostgreSQL accepts port 5432 from the API, the daemon and the migration job of the release.
- The API accepts port 8000 from the pods of `networkPolicy.ingressNamespace` (default `ingress-nginx`) and from `networkPolicy.extraApiFrom`, and port 9100 from the pods of `networkPolicy.metricsNamespace` (default `monitoring`).
- Nothing connects to the daemon or the migration job.
- The daemon connects only to DNS, PostgreSQL and port 443 of any address (`networkPolicy.restrictDaemonEgress`). Every endpoint in `config` and in both Secrets must then be https on port 443; add other targets in `networkPolicy.extraDaemonEgress`.

Policies only add permissions to each other. Where the cluster itself allows more (for example all traffic inside a namespace), that still applies. Name the namespace of your ingress controller; a controller that is not a pod of a namespace (Cilium's ingress, for example) is allowed with a policy of the cluster's own kind.

## Parameters

### Images

| Name                               | Description                                                                                                                    | Value                             |
| ---------------------------------- | ------------------------------------------------------------------------------------------------------------------------------ | --------------------------------- |
| `api.image.repository`             | Image repository of the API                                                                                                    | `scholtz2/aramid-explorer-api`    |
| `api.image.digest`                 | Image digest of the API (`sha256:<64 hex>`), required. Tags are never used. The migration job runs this image too              | `""`                              |
| `api.image.pullPolicy`             | Image pull policy of the API                                                                                                   | `IfNotPresent`                    |
| `api.replicaCount`                 | Number of API pods                                                                                                             | `2`                               |
| `api.resources.requests.cpu`       | CPU request of an API pod                                                                                                      | `250m`                            |
| `api.resources.requests.memory`    | Memory request of an API pod                                                                                                   | `256Mi`                           |
| `api.resources.limits.cpu`         | CPU limit of an API pod                                                                                                        | `500m`                            |
| `api.resources.limits.memory`      | Memory limit of an API pod                                                                                                     | `1024Mi`                          |
| `daemon.image.repository`          | Image repository of the daemon                                                                                                 | `scholtz2/aramid-explorer-daemon` |
| `daemon.image.digest`              | Image digest of the daemon (`sha256:<64 hex>`), required. Tags are never used                                                  | `""`                              |
| `daemon.image.pullPolicy`          | Image pull policy of the daemon                                                                                                | `IfNotPresent`                    |
| `daemon.resources.requests.cpu`    | CPU request of the daemon                                                                                                      | `200m`                            |
| `daemon.resources.requests.memory` | Memory request of the daemon                                                                                                   | `256Mi`                           |
| `daemon.resources.limits.cpu`      | CPU limit of the daemon                                                                                                        | `2`                               |
| `daemon.resources.limits.memory`   | Memory limit of the daemon                                                                                                     | `2048Mi`                          |
| `imagePullSecrets`                 | Image pull secrets (list of `{name: ...}`)                                                                                     | `[]`                              |
| `nameOverride`                     | Overrides the chart name in the resource names                                                                                 | `""`                              |
| `fullnameOverride`                 | Overrides the full resource name prefix (default: release name, plus the chart name when the release name does not contain it) | `""`                              |

### Configuration and Secrets

| Name                          | Description                                                                                                                                                                                                                                                                                                                                  | Value |
| ----------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----- |
| `config`                      | Settings of the explorer that are not secret, as environment variables of the API, the daemon and the migration job (map of name to value; every value is written as a string, a number without an exponent). The chart itself sets `API_HOST` and `API_PORT`. The names are documented in the explorer's README. A change restarts the pods | `{}`  |
| `existingSecret`              | Name of the Secret with the keys `DATABASE_URL`, `ADMIN_API_KEY`, `POSTGRES_DB`, `POSTGRES_USER`, `POSTGRES_PASSWORD` and, optionally, `ALCHEMY_BASE_URL` and `ALCHEMY_ARBITRUM_URL`. Required (README.md, "Secrets")                                                                                                                        | `""`  |
| `endpointsSecret`             | Name of a Secret with lists of chain endpoints, for urls that carry an API key: any of the keys `ALGORAND_INDEXER_URLS`, `VOI_INDEXER_URLS`, `ARAMID_INDEXER_URLS`, `BASE_RPC_URLS`, `ARBITRUM_RPC_URLS`. The API and the daemon get them. The Secret and each key may be missing (README.md, "Secrets")                                     | `""`  |
| `killSwitch.mnemonicSecret`   | Name of a Secret with the key `KILL_SWITCH_ACCOUNT_MNEMONIC`, the signing account of the kill switch. Only the daemon gets it, and it does not start without that Secret. Empty: the daemon publishes no freeze. Never set it for an environment that is not production                                                                      | `""`  |
| `killSwitch.algodTokenSecret` | Name of a Secret with the key `KILL_SWITCH_ALGOD_TOKEN`, for a `KILL_SWITCH_ALGOD_URL` that wants a token. Only the daemon gets it. The Secret may be missing                                                                                                                                                                                | `""`  |

### Database migration

| Name                                  | Description                                                                                                                                                                                                                                                                                                                                               | Value   |
| ------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------- |
| `migration.enabled`                   | Run `python -m alembic upgrade head` with the new API image before every upgrade (a Helm `pre-upgrade` hook: the new API and daemon start only after it succeeded). A first install runs no job when the release has its own PostgreSQL (the daemon creates the schema when it starts); with `postgres.enabled=false` the job runs before the install too | `true`  |
| `migration.activeDeadlineSeconds`     | Time the migration job may take. Give `helm upgrade` a `--timeout` that is longer                                                                                                                                                                                                                                                                         | `1800`  |
| `migration.resources.requests.cpu`    | CPU request of the migration job                                                                                                                                                                                                                                                                                                                          | `200m`  |
| `migration.resources.requests.memory` | Memory request of the migration job                                                                                                                                                                                                                                                                                                                       | `256Mi` |
| `migration.resources.limits.cpu`      | CPU limit of the migration job                                                                                                                                                                                                                                                                                                                            | `1`     |
| `migration.resources.limits.memory`   | Memory limit of the migration job (bounded, so that an index build cannot take the memory of the node that also runs PostgreSQL)                                                                                                                                                                                                                          | `1Gi`   |

### PostgreSQL

| Name                                    | Description                                                                                                                                                                                                                   | Value                                                                     |
| --------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------- |
| `postgres.enabled`                      | Run a PostgreSQL in the release (false: `DATABASE_URL` of the Secret points to your own, which the daemon must be allowed to reach in `networkPolicy.extraDaemonEgress`)                                                      | `true`                                                                    |
| `postgres.image.repository`             | PostgreSQL image repository                                                                                                                                                                                                   | `postgres`                                                                |
| `postgres.image.tag`                    | PostgreSQL image tag, as a string (`--set-string`, or quoted in a values file). A new major version is never a plain upgrade: the image refuses to start on the data of the older one (README.md, "PostgreSQL major version") | `19`                                                                      |
| `postgres.image.digest`                 | PostgreSQL image digest (pins the tag, and wins over it: change or empty it together with the tag)                                                                                                                            | `sha256:4ea94de574c17f0372722806c949757050fbb1cd7648410fe45d6bba275cc00e` |
| `postgres.image.pullPolicy`             | PostgreSQL image pull policy                                                                                                                                                                                                  | `IfNotPresent`                                                            |
| `postgres.maxConnections`               | `max_connections` of PostgreSQL. The pools of the API pods and the daemon are sized against 100                                                                                                                               | `100`                                                                     |
| `postgres.resources.requests.cpu`       | CPU request of PostgreSQL                                                                                                                                                                                                     | `250m`                                                                    |
| `postgres.resources.requests.memory`    | Memory request of PostgreSQL                                                                                                                                                                                                  | `256Mi`                                                                   |
| `postgres.resources.limits.cpu`         | CPU limit of PostgreSQL                                                                                                                                                                                                       | `2`                                                                       |
| `postgres.resources.limits.memory`      | Memory limit of PostgreSQL                                                                                                                                                                                                    | `1024Mi`                                                                  |
| `postgres.persistence.existingClaim`    | Use this PersistentVolumeClaim for the data instead of creating one                                                                                                                                                           | `""`                                                                      |
| `postgres.persistence.storageClassName` | Storage class of the created claim (empty: the default class of the cluster, or no class when `volumeName` is set)                                                                                                            | `""`                                                                      |
| `postgres.persistence.volumeName`       | Bind the created claim to this PersistentVolume, one that a cluster admin created (empty: the storage class provides one)                                                                                                     | `""`                                                                      |
| `postgres.persistence.size`             | Size of the created claim                                                                                                                                                                                                     | `20Gi`                                                                    |

### Pods

| Name             | Description                            | Value |
| ---------------- | -------------------------------------- | ----- |
| `podAnnotations` | Annotations of the API and daemon pods | `{}`  |
| `nodeSelector`   | Node selector of all pods              | `{}`  |
| `tolerations`    | Tolerations of all pods                | `[]`  |
| `affinity`       | Affinity of all pods                   | `{}`  |

### Service and Ingress

| Name                        | Description                                                                                                                                                                                                                                                                                                                                                    | Value   |
| --------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------- |
| `service.port`              | Port of the API Service (the pods listen on 8000)                                                                                                                                                                                                                                                                                                              | `80`    |
| `ingress.enabled`           | Create an Ingress for the API and the web interface                                                                                                                                                                                                                                                                                                            | `false` |
| `ingress.className`         | Ingress class (`nginx`, `cilium`, ...). Empty: the default class of the cluster                                                                                                                                                                                                                                                                                | `""`    |
| `ingress.host`              | Host name of the explorer. Required when the Ingress is enabled                                                                                                                                                                                                                                                                                                | `""`    |
| `ingress.annotations`       | Annotations of the Ingress, for example `cert-manager.io/cluster-issuer: letsencrypt` and the rate limits of your ingress controller                                                                                                                                                                                                                           | `{}`    |
| `ingress.tls.enabled`       | Serve the host over TLS                                                                                                                                                                                                                                                                                                                                        | `true`  |
| `ingress.tls.secretName`    | Secret of the certificate (written by cert-manager when the annotation above names an issuer). Empty: `<full name>-tls`                                                                                                                                                                                                                                        | `""`    |
| `ingress.admin.blocked`     | Keep the admin API (`/api/admin`) off the Ingress: the path is routed to a Service without endpoints and answers 503 (checked with ingress-nginx and Cilium; README.md, "Admin API"). Reach the admin API with `kubectl port-forward`. false: the path gets an Ingress of its own with `ingress.admin.annotations`, for ingress-nginx (README.md, "Admin API") | `true`  |
| `ingress.admin.annotations` | Annotations of the Ingress of the admin API when it is not blocked. Restrict it there, for example `nginx.ingress.kubernetes.io/whitelist-source-range`; without a restriction the admin API is protected by its key only                                                                                                                                      | `{}`    |

### Network policy

| Name                                 | Description                                                                                                                                                                                                                                                              | Value           |
| ------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | --------------- |
| `networkPolicy.enabled`              | Create NetworkPolicies for the pods of the release: PostgreSQL accepts its own API, daemon and migration pods only, the API accepts the ingress controller on 8000 and the monitoring on 9100, nothing connects to the daemon. Needs a network plugin that enforces them | `true`          |
| `networkPolicy.ingressNamespace`     | Namespace of your ingress controller: its pods may connect to the API on port 8000 (empty: no namespace)                                                                                                                                                                 | `ingress-nginx` |
| `networkPolicy.extraApiFrom`         | More peers that may connect to the API on port 8000 (list of NetworkPolicyPeer)                                                                                                                                                                                          | `[]`            |
| `networkPolicy.metricsNamespace`     | Namespace of your Prometheus: its pods may read the metrics of the API pods on port 9100, which is in no Service and in no Ingress (empty: nobody)                                                                                                                       | `monitoring`    |
| `networkPolicy.restrictDaemonEgress` | Let the daemon (the pod that may hold the kill switch key) connect only to DNS, the PostgreSQL of the release and port 443 of any address. Every endpoint of `config` and of both Secrets must then be https on port 443                                                 | `true`          |
| `networkPolicy.extraDaemonEgress`    | More egress rules of the daemon (list of NetworkPolicyEgressRule), for example your own PostgreSQL or an endpoint on another port                                                                                                                                        | `[]`            |

