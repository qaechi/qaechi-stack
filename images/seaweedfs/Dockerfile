# SeaweedFS (Apache-2.0) as the stack's S3-compatible object store, with Alpine security updates.
# `weed mini` runs master, volume, filer and the S3 gateway in one process: enough for one host.
# For more capacity or redundancy, point the stack at AWS S3, Cloudflare R2 or a SeaweedFS
# cluster with QAECHI_S3_ENDPOINT_URL instead.
# The upstream entrypoint fixes /data ownership as root and then drops to the seaweed user.
ARG SEAWEEDFS_IMAGE
FROM ${SEAWEEDFS_IMAGE}
USER root
RUN apk upgrade --no-cache
