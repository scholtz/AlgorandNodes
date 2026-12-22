# aramid relay on s-01-de

`r1.yaml` holds the Helm values of the `aramid-relay` chart for server `s-01-de` of the biatec
Kubernetes cluster. The relay keeps its data in `/mnt/nvme1/aramid-relay-archival-3` on that server and is pinned
to it.

The relay is archival (`configOverrides`): the indexer on the same server
(`kubernetes/indexer/aramid-indexer/s-01-de`) reads the whole chain from it.

`/mnt/nvme1/aramid-relay` on the server is the data of the first, non-archival installation of
2026-11-29. It is unused once the `apps` run that installs the archival relay has finished
(`kubectl get pv` then shows the `-archival-` volume only); from then on it can be deleted.

**The algod version is pinned** in `r1.yaml` (`deployment.tag`, 5.1.2 by digest since
2026-12-22, synchronising from block 0 in `aramid-relay-archival-3`; 4.7.4 before, whose chain
stays in `aramid-relay-archival-2`), whatever the chart version says. Aramid allows notes of up to 131072 bytes, and algod 5.1.1 cannot decode such
transactions: it stopped at block 1740427 on this server. Raising the chart version does not
change the algod version here; remove the pin only when an image is known to follow the Aramid
chain past block 1740428. `/mnt/nvme1/aramid-relay-archival` holds the data of the earlier 5.1.1 node
and is unused once the `apps` run with this pin has finished; it can be deleted when the new
node is past block 1740428.

With 4.7.4, `configOverrides` also needed `DNSSecurityFlags: 0`: algod 4.7.4 cannot verify
the DNSSEC signatures of the bootstrap records any more (its root key is from before the 2026
rollover) and finds no peers. 5.1.x does not need it. Check that setting whenever the tag
changes. The indexer values (`i1.yaml`) name the same
image tag twice more, for the follower node and for the init container that gives conduit its
consensus file: lifting the pin here means changing those too.

There is no install script here. The release is installed by the `apps` playbook of the
`infra` repository (workflow **Run playbook**, playbook **apps**), which reads the release from
`helm.yml` of the private `config` repository:

- the chart version is pinned there. After a new algod version is released (charts are published
  by this repository), raise the version there and run `apps`;
- the values are read from `r1.yaml` on the `main` branch of this repository at the time of
  the run. To change a setting, push the change here and run `apps`;
- the data directory is created on the server by the same playbook, owned by uid 1000.

The gossip port of the relay is reachable from the internet on TCP **30914** of the server
(a NodePort service). The SRV record that announces the relay must name this port.

Check the node (read-only), on the server:

```bash
kubectl -n aramid-relay get pods,pvc
kubectl -n aramid-relay exec deploy/s-01-de-aramid-relay-mainnet-deployment -- goal node status
```
