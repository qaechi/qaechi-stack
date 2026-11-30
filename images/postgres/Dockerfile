# PostgreSQL with Alpine security updates, running as the postgres user from the start.
# The official entrypoint uses gosu only to drop root; starting as postgres skips that step,
# so the gosu binary (built with an old Go toolchain) is removed.
ARG POSTGRES_IMAGE
FROM ${POSTGRES_IMAGE}

RUN set -eu; \
    apk upgrade --no-cache; \
    rm -f /usr/local/bin/gosu; \
    mkdir -p /var/lib/postgresql /var/run/postgresql; \
    chown -R postgres:postgres /var/lib/postgresql /var/run/postgresql
USER postgres
