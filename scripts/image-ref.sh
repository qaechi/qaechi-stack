#!/usr/bin/env bash
# Prints the image the Scale stack runs for one entry of the Trivy scan list (eval: the Lite
# stack), after building it when this repository builds it. Used by the scans in .github/workflows/stack.yml and security.yml.
#   scripts/image-ref.sh parser         builds images/parser, prints its tag
#   scripts/image-ref.sh parser-ocr     the same with QAECHI_PARSER_IMAGE_VARIANT=ocr (Tesseract)
#   scripts/image-ref.sh TEMPO_IMAGE    prints the upstream image from versions.env
# STACK_DIR: the checkout to use (default: this one). security.yml points it at a release tag.
set -euo pipefail

name=${1:?usage: scripts/image-ref.sh <service or *_IMAGE variable>}
cd "${STACK_DIR:-$(dirname "$0")/..}"
if [ "$name" = parser-ocr ]; then
  export QAECHI_PARSER_IMAGE_VARIANT=ocr
  name=parser
fi

case "$name" in
  *_IMAGE)
    set -a; . ./versions.env; set +a
    echo "${!name}" ;;
  *)
    # Throwaway values: compose needs them to render the file, nothing is started.
    env_file=$(mktemp)
    printf 'QAECHI_INTERNAL_TOKEN=x\nGRAFANA_ADMIN_PASSWORD=x\nPOSTGRES_PASSWORD=x\n' > "$env_file"
    # Services behind a profile (seaweedfs) are built and listed only when it is on.
    export COMPOSE_PROFILES=lake,vectors,eval
    stack=scale
    if [ "$name" = eval ]; then stack=lite; fi
    compose=(docker compose --env-file versions.env --env-file "$env_file" -f "stacks/$stack/docker-compose.yml")
    "${compose[@]}" build "$name" >&2
    "${compose[@]}" config --format json | jq -r --arg s "$name" '.services[$s].image'
    rm -f "$env_file" ;;
esac
