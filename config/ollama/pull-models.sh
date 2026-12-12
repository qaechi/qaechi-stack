#!/bin/sh
# Downloads the models the stack uses into the ollama volume, once. Run by the ollama-init
# service of the ollama profile; a model already in the volume is checked, not downloaded again.
#   QAECHI_OLLAMA_MODELS   comma-separated, e.g. qwen3.8:27b,bge-m3
#   OLLAMA_HOST            the ollama service, http://ollama:11434
set -eu

models=$(printf '%s' "${QAECHI_OLLAMA_MODELS:?set QAECHI_OLLAMA_MODELS}" | tr ',' ' ')
for model in $models; do
  echo "pulling $model"
  ollama pull "$model"
done
ollama list
