# scholtz2/aramid-indexer: the official algorand/indexer release with the patch of this directory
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
RUN cd cmd/algorand-indexer && CGO_ENABLED=0 go build -trimpath \
    -ldflags "-X github.com/algorand/indexer/v3/version.Hash=${HASH} -X 'github.com/algorand/indexer/v3/version.ReleaseVersion=${VERSION}'" \
    -o /out/algorand-indexer

FROM ubuntu:24.04
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl jq \
    && rm -rf /var/lib/apt/lists/* \
    && (userdel -r ubuntu 2>/dev/null || true) \
    && useradd -ms /bin/bash -d /data -u 1000 algo
COPY --from=build /out/algorand-indexer /usr/local/bin/algorand-indexer
WORKDIR /data
USER algo
RUN mkdir /data/data
ENV INDEXER_DATA=/data/data
COPY --chown=algo:algo context/ .
CMD ["/bin/bash", "-ec", "/data/run.sh"]
