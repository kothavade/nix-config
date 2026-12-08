#!/usr/bin/env bash
set -euo pipefail

repo=storyteller-platform/storyteller
tag=web-v3.0.0-beta
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

token="$(curl -fsS --retry 3 "https://gitlab.com/jwt/auth?service=container_registry&scope=repository:$repo:pull" | jq -er '.token')"
curl -fsS --retry 3 \
  -H "Authorization: Bearer $token" \
  -H 'Accept: application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json' \
  -D "$scratch/headers" -o "$scratch/manifest" \
  "https://registry.gitlab.com/v2/$repo/manifests/$tag"
jq -e 'any(.manifests[]; .platform.os == "linux" and .platform.architecture == "arm64")' "$scratch/manifest" >/dev/null
digest="$(awk 'tolower($1) == "docker-content-digest:" { sub(/\r$/, "", $2); print $2 }' "$scratch/headers")"
[[ "$digest" =~ ^sha256:[[:xdigit:]]{64}$ ]]

version="$(curl -fsS --retry 3 'https://registry.npmjs.org/@storyteller%2Fghost-story/latest' | jq -er '.version')"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
jq -n --arg digest "$digest" '$digest' > machines/eris/storyteller-image.json
jq -n --arg version "$version" '$version' > machines/eos/ghost-story-version.json
