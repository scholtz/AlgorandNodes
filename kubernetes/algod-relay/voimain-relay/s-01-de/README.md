# voimain relay on s-01-de

`r1.yaml` holds the Helm values of the `voimain-relay` chart for server `s-01-de` of the biatec
Kubernetes cluster. The relay keeps its data in `/mnt/nvme2/voimain-relay-archival` on that server and is pinned
to it.

The relay is archival (`configOverrides`): the indexer on the same server
(`kubernetes/indexer/voimain-indexer/s-01-de`) reads the whole chain from it.

`/mnt/nvme2/voimain-relay` on the server is the data of the first, non-archival installation of
2026-11-29. It is unused once the `apps` run that installs the archival relay has finished
(`kubectl get pv` then shows the `-archival-` volume only); from then on it can be deleted.

There is no install script here. The release is installed by the `apps` playbook of the
`infra` repository (workflow **Run playbook**, playbook **apps**), which reads the release from
`helm.yml` of the private `config` repository:

- the chart version is pinned there. After a new algod version is released (charts are published
  by this repository), raise the version there and run `apps`;
- the values are read from `r1.yaml` on the `main` branch of this repository at the time of
  the run. To change a setting, push the change here and run `apps`;
- the data directory is created on the server by the same playbook, owned by uid 1000.

The gossip port of the relay is reachable from the internet on TCP **32087** of the server
(a NodePort service). The SRV record that announces the relay must name this port.

Check the node (read-only), on the server:

```bash
kubectl -n voimain-relay get pods,pvc
kubectl -n voimain-relay exec deploy/s-01-de-voimain-relay-deployment -- goal node status
```
