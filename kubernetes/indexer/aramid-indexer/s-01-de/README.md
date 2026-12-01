# aramid indexer on s-01-de

`i1.yaml` holds the Helm values of the `aramid-indexer` chart for server `s-01-de` of the biatec
Kubernetes cluster: postgres, a follower node, conduit and the indexer API, in namespace
`aramid-indexer`. The data is in `/mnt/nvme2/aramid-indexer/` (`db`, `conduit`, `follow-2`) on that server.

The follower node has one peer only, the archival aramid relay on the same server
(`kubernetes/algod-relay/aramid-relay/s-01-de`), and no DNS bootstrap. The indexer therefore
follows that relay and stops when the relay stops.

What has to exist outside this file, both in the private `config` repository:

- the namespace `aramid-relay` admits namespace `aramid-indexer` on TCP 14160 (`allow_from` in
  `namespaces.yml`). Without it the follower node has no peer at all and stays at round 0;
- the three directories, created by the `apps` playbook from `host_dirs` in `helm.yml`: `db`
  owned by uid 999 (postgres), `conduit` and `follow-2` by uid 1000. With a wrong owner the
  database does not start, and everything else waits for it.

Like the relay, the release is installed by the `apps` playbook of the `infra` repository from
`helm.yml` of the private `config` repository, which pins the chart version and reads `i1.yaml`
from `main` of this repository when it runs.

The indexer API runs image `scholtz2/aramid-indexer:v3.9.0-stable`, pinned in `i1.yaml`, because
the tag the chart named by default did not exist on Docker Hub on 2026-11-29. That image is
built by hand (`docker/indexer/aramidmain/aramid-indexer-<ver>.sh`); no release script moves
the pin, so look at it whenever the chart version is raised.

The follower node runs algod 4.7.4, pinned in `i1.yaml` for the same reason as the relay (see
its README): it has to match the relay. Its data is in `follow-2`; `follow` was written by
algod 5.1.1 and is unused once the `apps` run with this pin has finished; it can be deleted
when the indexer is past block 1740428.

Conduit takes the Aramid consensus file from the node image, through an init container set in
`i1.yaml`: its own image still carries the file of 2024 without protocol `aramidmain-v1.0/3`,
and conduit stopped at round 18901722 with it. That part of `i1.yaml` can go only when a
conduit image with the current file is really the one running here: a rebuild under the same
tag does not reach this server by itself (the image is cached, pull policy `IfNotPresent`), so
it needs a new tag, or `deploymentConduit.imagePullPolicy: Always`, set in `i1.yaml`. Check with
`kubectl -n aramid-indexer exec deploy/s-01-de-indexer-aramidmain-conduit-deployment -- grep -c aramidmain-v1.0/3 /data/consensus.json`
(0 = the image still has the old file).

Not public: there is no Ingress, and the database password and API tokens are the chart
defaults. Before the API is published they have to be replaced, and they must not be written
into this (public) file.

Progress (read-only), on the server:

```bash
kubectl -n aramid-indexer get pods,pvc
kubectl -n aramid-indexer logs deploy/s-01-de-indexer-aramidmain-conduit-deployment --tail 5
```
