# scholtz2/aramid-conduit: the official algorand/conduit release with the patch of this directory
# (consensus.json in the data directory adds the Aramid protocols). Built by
# docker/indexer/aramidmain/build-ci-images.sh in the "Release aramid indexer" workflow; the build
# context is assembled there (src/ = the patched source, context/ = start script, genesis and
# consensus file of the Aramid chain).
ARG GO_VERSION
FROM golang:${GO_VERSION}-bookworm AS build
WORKDIR /src
COPY src/ .
ARG VERSION
ARG HASH
ARG SHORT_HASH
# the generated sources are part of the release; go generate would only rewrite the docs
RUN cd cmd/conduit && CGO_ENABLED=0 go build -trimpath \
    -ldflags "-X github.com/algorand/conduit/version.Hash=${HASH} -X github.com/algorand/conduit/version.ShortHash=${SHORT_HASH} -X 'github.com/algorand/conduit/version.ReleaseVersion=${VERSION}'" \
    -o /out/conduit

FROM ubuntu:24.04
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl jq \
    && rm -rf /var/lib/apt/lists/* \
    && (userdel -r ubuntu 2>/dev/null || true) \
    && useradd -ms /bin/bash -d /data -u 1000 algo
COPY --from=build /out/conduit /usr/local/bin/conduit
WORKDIR /data
USER algo
RUN mkdir /data/data
ENV CONDUIT_DATA_DIR=/data/data
COPY --chown=algo:algo context/ .
CMD ["/bin/bash", "-ec", "/data/run.sh"]
