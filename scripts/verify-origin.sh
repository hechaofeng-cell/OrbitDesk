#!/usr/bin/env bash
set -euo pipefail
if [[ $# != 2 || ! -f "$1" || ! "$2" =~ ^[0-9a-f]{40}$ ]]; then
  echo 'Usage: verify-origin.sh FILE.zip FULL_COMMIT_SHA' >&2
  exit 2
fi
repo=hechaofeng-cell/OrbitDesk
gh attestation verify "$1" --repo "$repo" \
  --signer-workflow "$repo/.github/workflows/provenance.yml" \
  --source-ref refs/heads/main --source-digest "$2" --deny-self-hosted-runners
