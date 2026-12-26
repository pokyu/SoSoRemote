#!/bin/bash
# Explicit allowlist so deployment credentials and local databases never ship.
set -euo pipefail
cd "$(dirname "$0")/.."
output=${1:?provide a zip destination}
git archive --format=zip --prefix=SoSoRemote-Directory/ -o "$output" HEAD LICENSE \
    Service/{HTTPS.md,compose.yaml,compose.gateway.yaml,gateway.conf,health.mjs,check-public.mjs,check-compose.sh,directory.mjs,relay.mjs,check-relay.mjs,directory.test.mjs,https.test.mjs,relay.test.mjs}
unzip -tq "$output"
