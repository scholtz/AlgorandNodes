# Aramid Bridge Web

Runs the web application of the [Aramid bridge](https://github.com/AramidFinance/aramid-bridge) in Kubernetes: the static build served by nginx, with the runtime configuration of one environment.

Check out the source at [AlgorandNodes github repository](https://github.com/scholtz/AlgorandNodes/tree/main/helm/aramid-bridge-web). The application itself is in [projects/frontend](https://github.com/AramidFinance/aramid-bridge/tree/main/projects/frontend) of the bridge repository.

## What the chart creates

| Object | Purpose |
|---|---|
| Deployment `<release>-aramid-bridge-web` | the web application: non-root (uid 101), read-only root file system with an `emptyDir` on `/tmp`, no capabilities, no service account token |
| ConfigMap `<release>-aramid-bridge-web-config` | `config.json`, mounted to `/app/config.json`. A change restarts the pods |
| Service `<release>-aramid-bridge-web` | port 8080 |
| Ingress `<release>-aramid-bridge-web` | only with `ingress.enabled` |

A release whose name contains `aramid-bridge-web` uses the release name alone for all of them. The chart creates no Secret and needs none: everything in `config.json` is served to the browser.

## Install

The chart is signed. Its published versions never change; every change of the chart is a new version. Install a version by number and verify its signature against the key of this repository (fingerprint `E6D15A976F5B000A8497C2CE59728E6A5703F520`):

```bash
helm repo add biatec-repo https://scholtz.github.io/AlgorandNodes/helm/
helm repo update

# the public key as a keyring helm reads; check the fingerprint it prints
curl -fsSL https://scholtz.github.io/AlgorandNodes/helm/pubkey.asc -o biatec-helm.asc
gpg --show-keys --with-fingerprint biatec-helm.asc
gpg --dearmor < biatec-helm.asc > biatec-helm.gpg

cat > aramid-bridge-web-values.yaml <<'EOF'
ingress:
  enabled: true
  className: nginx
  hosts: [bridge.example.com]
  annotations:
    cert-manager.io/cluster-issuer: letsencrypt
EOF

helm upgrade --install aramid-bridge-web biatec-repo/aramid-bridge-web --version 1.0.0 --verify --keyring biatec-helm.gpg \
  --namespace aramid-web --values aramid-bridge-web-values.yaml \
  --set image.digest=sha256:<digest of the build> --set-file configJson=config.json --wait
```

The namespace must exist. `config.json` is the configuration file of the environment (`projects/frontend/k8s/<environment>/config.json` of the bridge repository). Pass it with `--set-file`, so that it reaches the pod byte for byte.

Quote the CPU values of `resources` in a values file (or use `--set-string`): the schema of the chart wants strings there.

The image is chosen by digest only (`image.digest`); the chart refuses a tag. The digest of a build is in the summary of the pipeline run that built it.

## Response headers

The image sends the security headers itself (Content-Security-Policy, `Strict-Transport-Security`, `X-Frame-Options` and others). Do not add a second `Strict-Transport-Security` with an annotation of the ingress controller: browsers honour only the first one.

## Parameters

### Image

| Name               | Description                                                                                                                    | Value                            |
| ------------------ | ------------------------------------------------------------------------------------------------------------------------------ | -------------------------------- |
| `image.repository` | Image repository of the web application                                                                                        | `scholtz2/aramid-bridge-web-app` |
| `image.digest`     | Image digest (`sha256:<64 hex>`), required. Tags are never used: a digest names exactly the build that was tested              | `""`                             |
| `image.pullPolicy` | Image pull policy                                                                                                              | `IfNotPresent`                   |
| `imagePullSecrets` | Image pull secrets (list of `{name: ...}`)                                                                                     | `[]`                             |
| `nameOverride`     | Overrides the chart name in the resource names                                                                                 | `""`                             |
| `fullnameOverride` | Overrides the full resource name prefix (default: release name, plus the chart name when the release name does not contain it) | `""`                             |

### Application

| Name                        | Description                                                                                                                                                                                          | Value   |
| --------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------- |
| `configJson`                | Content of `/app/config.json`, the runtime configuration of the web application, as one JSON text. Required. Pass the file as it is: `--set-file configJson=config.json`. A change restarts the pods | `""`    |
| `replicaCount`              | Number of pods                                                                                                                                                                                       | `1`     |
| `resources.requests.cpu`    | CPU request                                                                                                                                                                                          | `50m`   |
| `resources.requests.memory` | Memory request                                                                                                                                                                                       | `64Mi`  |
| `resources.limits.cpu`      | CPU limit                                                                                                                                                                                            | `500m`  |
| `resources.limits.memory`   | Memory limit                                                                                                                                                                                         | `256Mi` |
| `podAnnotations`            | Annotations of the pods                                                                                                                                                                              | `{}`    |
| `nodeSelector`              | Node selector of the pods                                                                                                                                                                            | `{}`    |
| `tolerations`               | Tolerations of the pods                                                                                                                                                                              | `[]`    |
| `affinity`                  | Affinity of the pods                                                                                                                                                                                 | `{}`    |

### Service and Ingress

| Name                     | Description                                                                                                                                                                                          | Value   |
| ------------------------ | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------- |
| `service.port`           | Port of the Service (the pods listen on 8080)                                                                                                                                                        | `8080`  |
| `ingress.enabled`        | Create an Ingress                                                                                                                                                                                    | `false` |
| `ingress.className`      | Ingress class (`nginx`, `cilium`, ...). Empty: the default class of the cluster                                                                                                                      | `""`    |
| `ingress.hosts`          | Host names the web application is served on (list of strings). Required when the Ingress is enabled                                                                                                  | `[]`    |
| `ingress.annotations`    | Annotations of the Ingress, for example `cert-manager.io/cluster-issuer: letsencrypt`. Do not add a `Strict-Transport-Security` header here: the image sends one, and browsers honour only the first | `{}`    |
| `ingress.tls.enabled`    | Serve the hosts over TLS                                                                                                                                                                             | `true`  |
| `ingress.tls.secretName` | Secret of the certificate (written by cert-manager when the annotation above names an issuer). Empty: `<full name>-tls`                                                                              | `""`    |

