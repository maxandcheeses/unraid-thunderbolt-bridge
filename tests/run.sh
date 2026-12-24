#!/bin/bash
# Runs the tests in a throwaway container with its own network namespace, so nothing on this machine changes.
# Needs Docker. NET_ADMIN lets the tests create bridges and dummy interfaces inside the container only.
set -euo pipefail
cd "$(dirname "$0")/.."
IMAGE=thunderbolt-bridge-test
# A rebuild needs Docker Hub; when it can't be reached (or rate-limits), an image built earlier is used.
docker build -q -t "$IMAGE" - >/dev/null <<'EOF' || docker image inspect "$IMAGE" >/dev/null
FROM debian:13-slim
RUN apt-get update -qq && apt-get install -y -qq --no-install-recommends iproute2 ethtool php-cli util-linux >/dev/null && rm -rf /var/lib/apt/lists/*
EOF
docker run --rm --cap-add NET_ADMIN -v "$PWD/source/thunderbolt-bridge:/plugin:ro" -v "$PWD/tests:/tests:ro" "$IMAGE" \
  bash -c 'bash /tests/engine.sh && bash /tests/parity.sh && bash /tests/backend.sh'
