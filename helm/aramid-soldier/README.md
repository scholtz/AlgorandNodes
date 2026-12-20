# Aramid Soldier

Runs one soldier of the [Aramid bridge](https://github.com/AramidFinance/aramid-bridge) (the validator and relayer that signs the bridge's releases) in Kubernetes, together with the Redis it needs.

Check out the source at [AlgorandNodes github repository](https://github.com/scholtz/AlgorandNodes/tree/main/helm/aramid-soldier). The soldier itself is documented in [projects/soldier-app](https://github.com/AramidFinance/aramid-bridge/tree/main/projects/soldier-app) of the bridge repository: its `README.md` ("Run a soldier") describes the files of `env/`, the secure storage and the provider rules.

**The soldier pod holds the soldier's private keys.** One release of this chart is one soldier. Never run two releases with the same keys, for example a stage and a production soldier with one key: two soldiers on one key sign and send everything twice. The chart runs the soldier as a StatefulSet of one replica: Kubernetes starts the new pod only after the old one is gone, also when its node stops answering (it does not replace the pod of an unreachable node until the pod is confirmed deleted). Never force-delete the soldier pod (`kubectl delete pod --force`) while its node may still run it.

## What the chart creates

| Object | Purpose |
|---|---|
| StatefulSet `<release>-aramid-soldier` (pod `<release>-aramid-soldier-0`) and its headless Service | the soldier: one replica, non-root (uid 1000), read-only root file system, no capabilities, no service account token; ready once it wrote its ready file |
| PersistentVolumeClaim `<release>-aramid-soldier-state` | the baseline of the public configuration (the last configuration the soldier applied). Kept on `helm uninstall` |
| StatefulSet, Service and PersistentVolumeClaim `<release>-aramid-soldier-redis` | Redis 8 with a password and AOF persistence (`redis.enabled`). The claim is kept on `helm uninstall` |
| NetworkPolicies | nothing may connect to the soldier; Redis accepts the soldier of this release only (`networkPolicy.enabled`) |
| Deployment `<release>-aramid-soldier-kill-switch` | only with `killSwitchPod.enabled`, for an incident: see "Kill switch" |

The chart creates no Secret. You create them, so no key or password ever passes through a values file or the Helm release history.

## Before you install

- An Aramid relay (algod) and an Aramid indexer the soldier can reach. The soldier reads the soldier messages and the kill switch channel through the indexer, which must allow `address-role` queries. The `aramid-indexer` chart of this repository, or your own indexer with `--enable-all-parameters`.
- The soldier's configuration from the bridge maintainers, and your own keys and RPC endpoints (an archival algod per AVM chain, a provider that differs from the other soldiers' where possible; `projects/soldier-app/README.md`, "Chain providers").
- The digest of the soldier release to run (see "Upgrade to a new soldier release").

## Secrets

Create the namespace and three Secrets. Do it from files on a machine you trust, and delete the plain files afterwards. Never commit them.

1. **The files of `env/`** (`config.existingSecret`). Every key of the Secret becomes a file in `/usr/src/app/env`, mounted read-only:

   | Key | Content |
   |---|---|
   | `app.json` | application settings, including the required `killSwitch` block (without a valid one the soldier runs but signs nothing) |
   | `data.json` | the secure storage: `{"encryption": "aes256GcmKeyEnv", "data": "..."}` made by `cicd/encryptSecureStorage.ts` of the soldier app. Use this, not a plain `secure.json` |
   | `secure.json` | only for a plain storage (not recommended): keys and RPC endpoints per chain |
   | `redis.json` | `{"url": "redis://:<redis password>@<release>-aramid-soldier-redis:6379"}` when `redis.enabled` |
   | `ipfs.json` | the IPFS endpoint the soldier publishes to (if it does) |
   | `public-configuration.applied.json` | optional: a pinned baseline of the public configuration. It is copied to the state volume on start when that has none, never over an existing one |

   ```bash
   kubectl create namespace aramid-soldier
   kubectl -n aramid-soldier create secret generic soldier-env \
     --from-file=app.json --from-file=data.json --from-file=redis.json --from-file=ipfs.json
   ```

2. **The key of the secure storage** (`secureConfigKey.existingSecret`), a separate Secret, so that the key never sits next to the data it decrypts:

   ```bash
   # 32 random bytes as hex, generated straight into the file (never echo it), without a trailing newline:
   # the soldier takes the value as it is and refuses anything but 64 hex characters
   openssl rand -hex 32 | tr -d '\n' > secure-config-key && chmod 600 secure-config-key
   kubectl -n aramid-soldier create secret generic soldier-secure-key --from-file=SECURE_CONFIG_KEY=secure-config-key
   ```

3. **The Redis password** (`redis.auth.existingSecret`). Use a hex password: it is written into the Redis configuration as it is, and the same value goes into the url of `redis.json`:

   ```bash
   openssl rand -hex 32 | tr -d '\n' > redis-password && chmod 600 redis-password
   kubectl -n aramid-soldier create secret generic soldier-redis --from-file=password=redis-password
   ```

Anyone who can read Secrets in the namespace, `exec` into the soldier pod or create pods there can take the soldier's key. Give that right to the soldier's operator only, and run the soldier in a namespace of its own, preferably on a cluster that holds nothing else of value. Enable encryption of Secrets at rest if your cluster offers it.

## Install

The chart is signed. Its published versions never change; every change of the chart is a new version. Install a version by number and verify its signature against the key of this repository (fingerprint `E6D15A976F5B000A8497C2CE59728E6A5703F520`):

```bash
helm repo add biatec-repo https://scholtz.github.io/AlgorandNodes/helm/
helm repo update

# the public key as a keyring helm reads; check the fingerprint it prints
curl -fsSL https://scholtz.github.io/AlgorandNodes/helm/pubkey.asc -o biatec-helm.asc
gpg --show-keys --with-fingerprint biatec-helm.asc
gpg --dearmor < biatec-helm.asc > biatec-helm.gpg

cat > aramid-soldier-values.yaml <<'EOF'
image:
  digest: "sha256:<digest of the soldier release>"
config:
  existingSecret: soldier-env
secureConfigKey:
  existingSecret: soldier-secure-key
redis:
  auth:
    existingSecret: soldier-redis
  persistence:
    storageClassName: ""   # the default class of the cluster; name a class that retains its volumes
state:
  storageClassName: ""
EOF

# review what will be created
helm template soldier biatec-repo/aramid-soldier --version 1.0.0 --namespace aramid-soldier --values aramid-soldier-values.yaml
helm install soldier biatec-repo/aramid-soldier --version 1.0.0 --verify --keyring biatec-helm.gpg \
  --namespace aramid-soldier --values aramid-soldier-values.yaml
```

Check it:

```bash
kubectl -n aramid-soldier get pods                       # soldier READY 1/1 once it has started
kubectl -n aramid-soldier logs soldier-aramid-soldier-0 -c soldier --tail 100
```

The soldier logs never contain a key, but library errors can quote an RPC url with its API key: treat the logs as confidential. Run the read-only `cicd/smokeTest.ts` of the soldier app (from a checkout, with the same configuration) to check the installation against the real networks.

## Upgrade to a new soldier release

The soldier image is chosen by digest only (`image.digest`); the chart refuses a tag. The bridge's release workflow publishes `scholtz2/aramid-soldier-app` as `sha-<commit>`, and tags a released digest `release-<date>-<run>` and `production`. Take the digest from the release announcement of the maintainers, check it, then:

```bash
# the digest the release tag points to
docker buildx imagetools inspect scholtz2/aramid-soldier-app:release-<date>-<run>

helm upgrade soldier biatec-repo/aramid-soldier --version 1.0.0 --verify --keyring biatec-helm.gpg \
  --namespace aramid-soldier --reset-then-reuse-values --set image.digest=sha256:<digest>
```

Name the chart version you run (`helm list -n aramid-soldier` shows it); move to a newer chart version on purpose, after reading its changes. `--reset-then-reuse-values` keeps your values and takes the defaults of the chart version for anything you did not set (`--reuse-values` would drop new defaults). The old soldier stops before the new one starts. To roll back, set the previous digest. If the new soldier never became ready (it
fails its start), Kubernetes keeps that pod after the rollback: delete it once, without `--force`, so the StatefulSet starts the
previous version (`kubectl -n aramid-soldier delete pod soldier-aramid-soldier-0`; the same for `-redis-0` after a failed Redis
change). A change of a Secret is picked up on the next start: `kubectl -n aramid-soldier rollout restart statefulset/soldier-aramid-soldier`.

## Kill switch

The kill switch (`projects/soldier-app/docs/kill-switch.md` of the bridge repository) is run inside the soldier pod, with the soldier's own configuration and key. The command writes its log files below its working directory, so run it from a directory of its own in `/tmp`, away from the soldier's logs:

```bash
ks() { kubectl -n aramid-soldier exec soldier-aramid-soldier-0 -c soldier -- sh -c 'mkdir -p /tmp/kill-switch-cli && cd /tmp/kill-switch-cli &&
  exec env consoleLogLevel=fatal /usr/src/app/node_modules/.bin/tsx /usr/src/app/cicd/killSwitch.ts "$@"' ks "$@"; }

ks status
ks freeze --reason "<what happened>"
```

The arguments of `freeze`, `vote-unfreeze` and the other commands are in `kill-switch.md`.

If the soldier pod cannot run (it fails its start, its node is gone), switch on the kill switch pod, which has the soldier's image, configuration and key but runs no soldier, and run the command there:

```bash
helm upgrade soldier biatec-repo/aramid-soldier --version 1.0.0 --verify --keyring biatec-helm.gpg \
  --namespace aramid-soldier --reset-then-reuse-values --set killSwitchPod.enabled=true
ks() { kubectl -n aramid-soldier exec deploy/soldier-aramid-soldier-kill-switch -- sh -c 'mkdir -p /tmp/kill-switch-cli && cd /tmp/kill-switch-cli &&
  exec env consoleLogLevel=fatal /usr/src/app/node_modules/.bin/tsx /usr/src/app/cicd/killSwitch.ts "$@"' ks "$@"; }
ks freeze --reason "<what happened>"
```

It is scheduled like the soldier (`nodeSelector`, `tolerations`, `affinity`). If the soldier is pinned to a node that is gone, give the
kill switch pod a node of its own with `killSwitchPod.nodeSelector` / `tolerations` / `affinity`, still a node you trust with the key.
Switch it off again (`--set killSwitchPod.enabled=false`) once the incident is over: it is one more pod that holds the key.

## Redis

The soldier does not start without Redis, and it neither signs nor submits while Redis is down. Redis holds trusted state: the record of what this soldier signed (so it never signs a second release of one lock), the processed transfers and the round cursors. Losing it, or letting someone else write to it, weakens those guards. Therefore:

- keep `redis.persistence` on a storage class that retains its volumes, and back the volume up;
- never expose Redis outside the namespace (the chart creates a ClusterIP Service and a NetworkPolicy that admits the soldier only);
- with `redis.enabled=false`, run your own Redis with a password, AOF persistence with `appendfsync always`, `maxmemory-policy noeviction`, and point `redis.json` to it.

## Key rotation

A key rotation of a soldier is a configuration change (`previousSoldierAccount` in the secure storage, a new soldier set in the public configuration) followed by a rekey of the bridge escrow; the procedure is `projects/soldier-app/docs/key-rotation.md` of the bridge repository. With this chart: update the `soldier-env` Secret (or `data.json` in it) and restart the soldier (`kubectl -n aramid-soldier rollout restart statefulset/soldier-aramid-soldier`).

## Parameters

### Soldier image

| Name               | Description                                                                                                                    | Value                         |
| ------------------ | ------------------------------------------------------------------------------------------------------------------------------ | ----------------------------- |
| `image.repository` | Image repository of the soldier app                                                                                            | `scholtz2/aramid-soldier-app` |
| `image.digest`     | Image digest (`sha256:<64 hex>`), required. Take it from the release of the soldier app; tags are never used                   | `""`                          |
| `image.pullPolicy` | Image pull policy                                                                                                              | `IfNotPresent`                |
| `imagePullSecrets` | Image pull secrets (list of `{name: ...}`)                                                                                     | `[]`                          |
| `nameOverride`     | Overrides the chart name in the resource names                                                                                 | `""`                          |
| `fullnameOverride` | Overrides the full resource name prefix (default: release name, plus the chart name when the release name does not contain it) | `""`                          |

### Soldier configuration

| Name                             | Description                                                                                                                                                                                                                                                                                                   | Value               |
| -------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------- |
| `config.existingSecret`          | Name of the Secret that holds the files of `env/` (`app.json`, `redis.json`, `ipfs.json`, `data.json` and, for a plain storage, `secure.json`; optionally the pinned baseline `public-configuration.applied.json`). Required. Every key of the Secret becomes a file in `/usr/src/app/env`, mounted read-only | `""`                |
| `secureConfigKey.existingSecret` | Secret that holds `SECURE_CONFIG_KEY`, the AES-256-GCM key of an encrypted `env/data.json` (`encryption: aes256GcmKeyEnv`). Keep it in another Secret than `config.existingSecret`. Empty: the variable is not set (a plain storage)                                                                          | `""`                |
| `secureConfigKey.key`            | Key in that Secret                                                                                                                                                                                                                                                                                            | `SECURE_CONFIG_KEY` |
| `consoleLogLevel`                | Console log level of the soldier (`fatal`, `error`, `warn`, `info`, `debug`)                                                                                                                                                                                                                                  | `info`              |
| `extraEnv`                       | Extra environment variables of the soldier container (list of EnvVar). Never put a secret value here: use `valueFrom.secretKeyRef`                                                                                                                                                                            | `[]`                |

### Soldier pod

| Name                                 | Description                                    | Value   |
| ------------------------------------ | ---------------------------------------------- | ------- |
| `resources.requests.cpu`             | CPU request of the soldier                     | `250m`  |
| `resources.requests.memory`          | Memory request of the soldier                  | `512Mi` |
| `resources.limits.memory`            | Memory limit of the soldier                    | `2Gi`   |
| `terminationGracePeriodSeconds`      | Time the soldier gets to stop                  | `60`    |
| `readinessProbe.initialDelaySeconds` | Delay before the first check of the ready file | `10`    |
| `readinessProbe.periodSeconds`       | Period of the check of the ready file          | `10`    |
| `nodeSelector`                       | Node selector of the pods                      | `{}`    |
| `tolerations`                        | Tolerations of the pods                        | `[]`    |
| `affinity`                           | Affinity of the pods                           | `{}`    |
| `podAnnotations`                     | Annotations of the soldier pod                 | `{}`    |

### Persistent state of the soldier

| Name                     | Description                                                                  | Value |
| ------------------------ | ---------------------------------------------------------------------------- | ----- |
| `state.existingClaim`    | Use this PersistentVolumeClaim for the state folder instead of creating one  | `""`  |
| `state.storageClassName` | Storage class of the created claim (empty: the default class of the cluster) | `""`  |
| `state.size`             | Size of the created claim                                                    | `1Gi` |

### Logs

| Name                    | Description                                                                                                                                                                                                                                 | Value   |
| ----------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------- |
| `logs.persistence`      | Keep the log files (`logs/`) on a PersistentVolumeClaim; false: an emptyDir (the container log stays in Kubernetes either way)                                                                                                              | `false` |
| `logs.existingClaim`    | Use this PersistentVolumeClaim for the logs instead of creating one                                                                                                                                                                         | `""`    |
| `logs.storageClassName` | Storage class of the created claim (empty: the default class of the cluster)                                                                                                                                                                | `""`    |
| `logs.size`             | Size of the created claim, or the size limit of the emptyDir (the soldier keeps its debug log 31 days, its error and info logs 14 days, files of up to 100 MB: an emptyDir over the limit evicts the pod, a full claim stops the log files) | `20Gi`  |

### Redis

| Name                                 | Description                                                                                                                                                                                                                                               | Value                                                                     |
| ------------------------------------ | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------- |
| `redis.enabled`                      | Run a Redis next to the soldier (false: use your own and point `env/redis.json` to it)                                                                                                                                                                    | `true`                                                                    |
| `redis.image.repository`             | Redis image repository                                                                                                                                                                                                                                    | `redis`                                                                   |
| `redis.image.tag`                    | Redis image tag                                                                                                                                                                                                                                           | `8.12.2-alpine`                                                           |
| `redis.image.digest`                 | Redis image digest (pins the tag)                                                                                                                                                                                                                         | `sha256:7c001f908c1ff6b7cb87fabf75dce17abea4de0f4a4a1e26d94a43a7c2a4ddb2` |
| `redis.image.pullPolicy`             | Redis image pull policy                                                                                                                                                                                                                                   | `IfNotPresent`                                                            |
| `redis.auth.existingSecret`          | Secret that holds the Redis password. Required when redis.enabled. Use a hex password (`openssl rand -hex 32`): it is written into the Redis configuration as it is                                                                                       | `""`                                                                      |
| `redis.auth.key`                     | Key of the password in that Secret                                                                                                                                                                                                                        | `password`                                                                |
| `redis.persistence.existingClaim`    | Use this PersistentVolumeClaim for `/data` instead of creating one                                                                                                                                                                                        | `""`                                                                      |
| `redis.persistence.storageClassName` | Storage class of the created claim (empty: the default class of the cluster)                                                                                                                                                                              | `""`                                                                      |
| `redis.persistence.size`             | Size of the created claim                                                                                                                                                                                                                                 | `5Gi`                                                                     |
| `redis.maxmemory`                    | Memory Redis may use for data (`maxmemory`, policy `noeviction`: when full, Redis refuses writes and the soldier signs nothing, nothing is evicted). Keep it at about half of the memory limit: an AOF rewrite forks Redis, and the copy needs memory too | `500mb`                                                                   |
| `redis.resources.requests.cpu`       | CPU request of Redis                                                                                                                                                                                                                                      | `100m`                                                                    |
| `redis.resources.requests.memory`    | Memory request of Redis                                                                                                                                                                                                                                   | `256Mi`                                                                   |
| `redis.resources.limits.memory`      | Memory limit of Redis                                                                                                                                                                                                                                     | `1Gi`                                                                     |

### Kill switch pod

| Name                         | Description                                                                                                                                                                                                                    | Value   |
| ---------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ------- |
| `killSwitchPod.enabled`      | Run a pod with the soldier's image, configuration and key that runs no soldier, for `cicd/killSwitch.ts freeze` while the soldier pod cannot run (README.md, "Kill switch"). Off by default: switch it on for an incident only | `false` |
| `killSwitchPod.nodeSelector` | Node selector of the kill switch pod (empty: the soldier's `nodeSelector`). Set it when the soldier is pinned to a node that is gone                                                                                           | `{}`    |
| `killSwitchPod.tolerations`  | Tolerations of the kill switch pod (empty: the soldier's `tolerations`)                                                                                                                                                        | `[]`    |
| `killSwitchPod.affinity`     | Affinity of the kill switch pod (empty: the soldier's `affinity`)                                                                                                                                                              | `{}`    |

### Network policy

| Name                          | Description                                                                                                                                                                                                                                                       | Value  |
| ----------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------ |
| `networkPolicy.enabled`       | Create NetworkPolicies: no inbound traffic to the soldier, Redis reachable from the soldier pod only. Needs a network plugin that enforces them                                                                                                                   | `true` |
| `networkPolicy.soldierEgress` | Egress rules of the soldier (list of NetworkPolicyEgressRule). Empty: all egress is allowed (the soldier calls algod, indexer, RPC and IPFS endpoints that the chart does not know). With rules, the chart adds DNS (port 53) and the Redis of the release itself | `[]`   |
