# aramid indexer on s-01-de

`i1.yaml` holds the Helm values of the `aramid-indexer` chart for server `s-01-de` of the biatec
Kubernetes cluster: postgres, a follower node, conduit and the indexer API, in namespace
`aramid-indexer`. The data is in `/mnt/nvme2/aramid-indexer/` (`db`, `conduit`, `follow`) on that server.

The follower node has one peer only, the archival aramid relay on the same server
(`kubernetes/algod-relay/aramid-relay/s-01-de`), and no DNS bootstrap. The indexer therefore
follows that relay and stops when the relay stops.

Like the relay, the release is installed by the `apps` playbook of the `infra` repository from
`helm.yml` of the private `config` repository, which pins the chart version and reads `i1.yaml`
from `main` of this repository when it runs.

Not public: there is no Ingress, and the database password and API tokens are the chart
defaults. Before the API is published they have to be replaced, and they must not be written
into this (public) file.

Progress (read-only), on the server:

```bash
kubectl -n aramid-indexer get pods,pvc
kubectl -n aramid-indexer logs deploy/s-01-de-indexer-aramidmain-conduit-deployment --tail 5
```
