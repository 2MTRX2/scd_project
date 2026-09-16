#!/usr/bin/env bash
# Starts the router node.
#   scripts/router.sh router "kv1@host,kv2@host,kv3@host"
set -euo pipefail
cd "$(dirname "$0")/.."

NAME=${1:-router}
SEEDS=${2:-}

export KV_ROLE=router
export KV_SERVERS="$SEEDS"

exec elixir --sname "$NAME" --cookie "${KV_COOKIE:-kvstore}" -S mix run --no-halt
