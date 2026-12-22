# aramid indexer on s-01-de

`i1.yaml` holds the Helm values of the `aramid-indexer` chart for server `s-01-de` of the biatec
Kubernetes cluster: postgres, a follower node, conduit and the indexer API, in namespace
`aramid-indexer`. The data is in `/mnt/nvme2/aramid-indexer/` (`db-2`, `conduit-2`, `follow-3`) on that server.

The follower node has one peer only, the archival aramid relay on the same server
(`kubernetes/algod-relay/aramid-relay/s-01-de`), and no DNS bootstrap. The indexer therefore
follows that relay and stops when the relay stops.

What has to exist outside this file, both in the private `config` repository:

- the namespace `aramid-relay` admits namespace `aramid-indexer` on TCP 14160 (`allow_from` in
  `namespaces.yml`). Without it the follower node has no peer at all and stays at round 0;
- the three directories, created by the `apps` playbook from `host_dirs` in `helm.yml`: `db-2`
  owned by uid 999 (postgres), `conduit-2` and `follow-3` by uid 1000. With a wrong owner the
  database does not start, and everything else waits for it.

Like the relay, the release is installed by the `apps` playbook of the `infra` repository from
`helm.yml` of the private `config` repository, which pins the chart version and reads `i1.yaml`
from `main` of this repository when it runs.

Since 2026-12-22 (chart 3.11.2) indexer 3.11.2 and conduit 1.11.1 are the chart defaults,
named by tag and digest, built by the `Release aramid indexer` workflow of this repository with
the Aramid consensus file. A run of that workflow can republish the same chart version with new
digests, which an `apps` run then applies. The follower node is pinned in `i1.yaml` by digest to
the algod 5.1.2 image that matches the relay (`r1.yaml`): move the two together. `i1.yaml` needs
chart 3.11.2 or later: when it and the chart version in `helm.yml` change together, push the
`config` change first, merge here, and only then run `apps`. The database was filled again from block 0 in new directories (`db-2`,
`conduit-2`, `follow-3`). The earlier directories `db`, `conduit` and `follow-2` hold the
database of indexer 3.9 / conduit 1.9 (stopped at round 24150127, when the relay started again
from block 0) and the follower of algod 4.7.4: the way back, until the new database has caught
up; `follow` (algod 5.1.1) is unused.

Not public: there is no Ingress, and the database password and API tokens are the chart
defaults. Before the API is published they have to be replaced, and they must not be written
into this (public) file.

Progress (read-only), on the server:

```bash
kubectl -n aramid-indexer get pods,pvc
kubectl -n aramid-indexer logs deploy/s-01-de-indexer-aramidmain-conduit-deployment --tail 5
```
