#!/usr/bin/env bash
# Isolated synthetic acceptance only. Never points at a user's server.
set -euo pipefail

image=${MANGO_NEXTCLOUD_IMAGE:-nextcloud:35.0.3-apache@sha256:8b59ac6b521409e84ae084429f1cc9e4b381aa39d836ac38f7a03e9fb913fd9f}
export MANGO_NEXTCLOUD_USER=mangoci
export MANGO_NEXTCLOUD_PASSWORD="$(openssl rand -hex 18)"
container=
cleanup() {
  if [[ -n "$container" ]]; then docker stop "$container" >/dev/null 2>&1 || true; fi
}
trap cleanup EXIT
container=$(docker run --rm --detach --publish 127.0.0.1::80 \
    --env "NEXTCLOUD_ADMIN_USER=$MANGO_NEXTCLOUD_USER" \
    --env "NEXTCLOUD_ADMIN_PASSWORD=$MANGO_NEXTCLOUD_PASSWORD" \
    --env SQLITE_DATABASE=nextcloud \
    --env NEXTCLOUD_TRUSTED_DOMAINS=127.0.0.1 "$image")
address=$(docker port "$container" 80/tcp)
[[ "$address" =~ ^127\.0\.0\.1:[0-9]+$ ]]
ready=false
for attempt in $(seq 1 90); do
  if curl --noproxy '*' -fsS --max-time 4 "http://$address/status.php" 2>/dev/null |
      python3 -c 'import json,sys; j=json.load(sys.stdin); sys.exit(0 if j.get("installed") and not j.get("maintenance") else 1)' 2>/dev/null; then
    ready=true
    break
  fi
  sleep 2
done
if [[ "$ready" != true ]]; then
  echo 'Disposable Nextcloud did not become ready in time.' >&2
  exit 1
fi
export MANGO_NEXTCLOUD_ORIGIN="http://$address"
flutter test --no-pub --reporter expanded test/webdav_nextcloud_acceptance_test.dart
