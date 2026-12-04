# PostgreSQL with Alpine security updates and the pgvector extension, running as the postgres user
# from the start. The official entrypoint uses gosu only to drop root; starting as postgres skips
# that step, so the gosu binary (built with an old Go toolchain) is removed.
#
# pgvector is built from its release source, checked against PGVECTOR_SHA256, and the build tools
# are removed in the same layer. OPTFLAGS="" builds for any x86-64 or arm64 CPU, not only the
# build machine's; with_llvm=no skips JIT bitcode, which needs clang and llvm of the server's exact
# version. The extension is only installed here: qaechi-sink runs CREATE EXTENSION vector when
# QAECHI_SINK_VECTORS=on, and databases that do not use it are unchanged.
ARG POSTGRES_IMAGE
FROM ${POSTGRES_IMAGE}
ARG PGVECTOR_VERSION
ARG PGVECTOR_SHA256

RUN set -eu; \
    test -n "$PGVECTOR_VERSION" && test -n "$PGVECTOR_SHA256"; \
    apk upgrade --no-cache; \
    apk add --no-cache --virtual .pgvector-build build-base curl; \
    cd /tmp; \
    curl -fsSLo pgvector.tar.gz "https://github.com/pgvector/pgvector/archive/refs/tags/v${PGVECTOR_VERSION}.tar.gz"; \
    echo "${PGVECTOR_SHA256}  pgvector.tar.gz" | sha256sum -c -; \
    tar xzf pgvector.tar.gz; \
    make -C "pgvector-${PGVECTOR_VERSION}" OPTFLAGS="" with_llvm=no; \
    make -C "pgvector-${PGVECTOR_VERSION}" OPTFLAGS="" with_llvm=no install; \
    rm -rf /tmp/pgvector*; \
    apk del --no-network .pgvector-build; \
    rm -f /usr/local/bin/gosu; \
    mkdir -p /var/lib/postgresql /var/run/postgresql; \
    chown -R postgres:postgres /var/lib/postgresql /var/run/postgresql
USER postgres
