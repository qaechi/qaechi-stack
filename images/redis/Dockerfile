# Redis with Alpine security updates, running as the redis user from the start.
# The official entrypoint switches users only to drop root; starting as redis skips that step.
ARG REDIS_IMAGE
FROM ${REDIS_IMAGE}

RUN set -eu; \
    apk upgrade --no-cache; \
    chown -R redis:redis /data
USER redis
