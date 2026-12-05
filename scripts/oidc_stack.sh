#!/usr/bin/env bash
#
# Starts the homeserver that delegates its login to Matrix Authentication
# Service, seeds an account on it, and signs in through the protocol the app
# uses.
#
# The primary stack in docker-compose.yml keeps a password flow, because every
# other integration test logs in with one, so nothing in this repo has ever
# faced the server the app's native OIDC code (lib/auth/oidc_login.dart) was
# written for. That left the flow covered only as far as bookkeeping: the SDK's
# own calls are MSC extension methods, which no test can intercept. Running a
# real provider is what catches the things a provider decides, above all which
# redirect URIs it will register at all -- MSC2966 conformance rejects a custom
# scheme that is not the reverse DNS of client_uri, and against that rule an
# app-side guess looks identical to a working login until a user tries it.
#
# Services live behind the "oidc" compose profile, so plain `docker compose up`
# neither starts them nor pays for them.
#
# Usage:
#   scripts/oidc_stack.sh          # start, seed, walk the flow
#   scripts/oidc_stack.sh down     # stop just the harness services
#
# Environment:
#   OIDC_ISSUER     provider base URL   (default http://localhost:8090)
#   MATRIX_SERVER   homeserver base URL (default http://localhost:8009)
#   OIDC_USER       account to create and use (default testuser1)
#   OIDC_PASSWORD   its password        (default testpass123)
#   STACK_TIMEOUT   seconds to wait per service (default 120)
#
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

ISSUER="${OIDC_ISSUER:-http://localhost:8090}"
HOMESERVER="${MATRIX_SERVER:-http://localhost:8009}"
ACCOUNT="${OIDC_USER:-testuser1}"
PASSWORD="${OIDC_PASSWORD:-testpass123}"
TIMEOUT="${STACK_TIMEOUT:-120}"

# The image is distroless: no shell as the entrypoint, so mas-cli has to be
# named in full and its config passed explicitly.
mas_cli=(exec -T mas /usr/local/bin/mas-cli -c /data/conf/config.yaml)

wait_for() {
    local label="$1" url="$2" waited=0
    # Readiness is a question, not an event: the port answers before MAS has
    # finished migrating its schema, so a failed attempt is expected noise.
    until curl -fsS -o /dev/null "$url" 2>/dev/null; do
        waited=$((waited + 2))
        if [ "$waited" -ge "$TIMEOUT" ]; then
            echo "Timed out after ${TIMEOUT}s waiting for $label ($url)." >&2
            echo "See: docker compose logs mas synapse-oidc" >&2
            exit 1
        fi
        sleep 2
    done
    echo "       $label is up"
}

if [ "${1:-up}" = "down" ]; then
    docker compose --profile oidc stop mas synapse-oidc
    echo "OIDC harness stopped. The databases stay; run without arguments to start again."
    exit 0
fi

echo "==> Starting the OIDC harness"
docker compose --profile oidc up -d mas synapse-oidc

# MAS migrates its schema and syncs its config on first start, and the image
# carries no healthcheck, so readiness is polled from here instead.
wait_for "Matrix Authentication Service" "$ISSUER/.well-known/openid-configuration"
wait_for "delegating homeserver" "$HOMESERVER/_matrix/client/v1/auth_metadata"

# The point of this homeserver: it has no password flow, which is what makes
# the app offer OIDC alone. If it answers flows again, the config drifted and
# the login page would fall back to a form this server cannot serve.
# A 404 here is the good answer: no login flows at all.
if curl -fsS "$HOMESERVER/_matrix/client/v3/login" 2>/dev/null | grep -q '"flows"'; then
    echo "The delegating homeserver offers a password flow; check" >&2
    echo "config/synapse-oidc/homeserver.yaml (password_config.enabled)." >&2
    exit 1
fi
echo "       delegating homeserver offers no password flow"

echo "==> Seeding $ACCOUNT"
if seeded="$(docker compose "${mas_cli[@]}" manage register-user "$ACCOUNT" \
        --yes --password "$PASSWORD" --ignore-password-complexity 2>&1)"; then
    echo "       created"
elif echo "$seeded" | grep -qi "already exists"; then
    echo "       already there"
else
    echo "$seeded" >&2
    exit 1
fi

echo "==> Signing in the way the app does"
OIDC_ISSUER="$ISSUER" MATRIX_SERVER="$HOMESERVER" \
    OIDC_USER="$ACCOUNT" OIDC_PASSWORD="$PASSWORD" \
    python3 scripts/oidc_roundtrip.py

cat <<SUMMARY

OIDC harness ready.
  provider   $ISSUER   (issuer in every token it signs)
  homeserver $HOMESERVER  (server_name oidc.matrix.local)
  account    $ACCOUNT

To point the app at it, enter this homeserver on the login screen:
  http://localhost:8009
and stop the harness with: scripts/oidc_stack.sh down
SUMMARY
