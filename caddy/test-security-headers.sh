#!/usr/bin/env bash
# ==============================================================================
# NextTurn Infrastructure - Caddy Security Header Regression Check
# Validates caddy/Caddyfile and verifies CSP & X-Frame-Options behavior through
# a live Caddy instance against mock Keycloak, Backend, and Frontend upstreams.
# ==============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CADDYFILE_PATH="${SCRIPT_DIR}/Caddyfile"
CADDY_IMAGE="${CADDY_IMAGE:-caddy:2.11.7}"

if [[ -n "${CONTAINER_ENGINE:-}" ]]; then
    ENGINE="${CONTAINER_ENGINE}"
elif command -v docker >/dev/null 2>&1; then
    ENGINE="docker"
elif command -v podman >/dev/null 2>&1; then
    ENGINE="podman"
else
    echo "ERROR: Neither docker nor podman is available." >&2
    exit 1
fi

SUFFIX="$$"
NET_NAME="nextturn-caddy-test-${SUFFIX}"
MOCK_CONTAINER="nextturn-mock-upstream-${SUFFIX}"
CADDY_CONTAINER="nextturn-caddy-under-test-${SUFFIX}"
TMP_DIR="$(mktemp -d)"

cleanup() {
    "${ENGINE}" rm -f "${CADDY_CONTAINER}" "${MOCK_CONTAINER}" >/dev/null 2>&1 || true
    "${ENGINE}" network rm "${NET_NAME}" >/dev/null 2>&1 || true
    rm -rf "${TMP_DIR}"
}
trap cleanup EXIT

echo "1. Validating ${CADDYFILE_PATH} with ${CADDY_IMAGE}..."
"${ENGINE}" run --rm \
    -v "${CADDYFILE_PATH}:/etc/caddy/Caddyfile:ro" \
    "${CADDY_IMAGE}" caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile

cat > "${TMP_DIR}/MockCaddyfile" <<'EOF'
{
    auto_https off
    admin off
}

# Mock Keycloak & Backend upstream (:8080)
:8080 {
    handle /realms/* {
        header Content-Security-Policy "frame-src 'self'; frame-ancestors 'self'; object-src 'none';"
        respond "keycloak-realm-ok" 200
    }
    handle /admin* {
        respond "keycloak-admin-ok" 200
    }
    handle {
        respond "backend-ok" 200
    }
}

# Mock Next.js Frontend upstream (:3000)
:3000 {
    handle /acme/widget* {
        header Content-Security-Policy "frame-ancestors 'self' https://partner.example.com"
        respond "widget-ok" 200
    }
    handle /acme/appointments/APT-123 {
        header Content-Security-Policy "frame-ancestors 'self' https://partner.example.com"
        respond "appointment-ok" 200
    }
    handle /no-origins/widget* {
        header Content-Security-Policy "frame-ancestors 'self'"
        respond "widget-self-only-ok" 200
    }
    handle {
        respond "frontend-ok" 200
    }
}
EOF

echo "2. Starting isolated test network and mock upstreams..."
"${ENGINE}" network create "${NET_NAME}" >/dev/null

"${ENGINE}" run -d \
    --name "${MOCK_CONTAINER}" \
    --network "${NET_NAME}" \
    --network-alias nextturn-keycloak \
    --network-alias nextturn-backend \
    --network-alias nextturn-frontend \
    -v "${TMP_DIR}/MockCaddyfile:/etc/caddy/Caddyfile:ro" \
    "${CADDY_IMAGE}" >/dev/null

"${ENGINE}" run -d \
    --name "${CADDY_CONTAINER}" \
    --network "${NET_NAME}" \
    -e "NEXTTURN_DOMAIN=http://:8080" \
    -e "KEYCLOAK_UPSTREAM=nextturn-keycloak:8080" \
    -e "BACKEND_UPSTREAM=nextturn-backend:8080" \
    -v "${CADDYFILE_PATH}:/etc/caddy/Caddyfile:ro" \
    "${CADDY_IMAGE}" >/dev/null

# Wait for Caddy to be ready
for _ in $(seq 1 30); do
    if "${ENGINE}" exec "${CADDY_CONTAINER}" wget -q -O /dev/null http://127.0.0.1:2019/config/ 2>/dev/null; then
        break
    fi
    sleep 0.2
done

fetch_headers() {
    local path="$1"
    "${ENGINE}" exec "${CADDY_CONTAINER}" wget -S -O /dev/null "http://127.0.0.1:8080${path}" 2>&1 || true
}

get_header() {
    local headers="$1"
    local name="$2"
    printf '%s\n' "${headers}" \
        | tr -d '\r' \
        | awk -F': ' -v target="$(echo "${name}" | tr '[:upper:]' '[:lower:]')" '
            {
                key=$1
                sub(/^[[:space:]]+/, "", key)
                if (tolower(key) == target) {
                    sub(/^[^:]+:[[:space:]]*/, "", $0)
                    print $0
                }
            }'
}

assert_eq() {
    local label="$1"
    local expected="$2"
    local actual="$3"
    if [[ "${actual}" != "${expected}" ]]; then
        echo "FAIL [${label}]: expected '${expected}', got '${actual}'" >&2
        exit 1
    fi
    echo "PASS [${label}]: ${actual}"
}

assert_empty() {
    local label="$1"
    local actual="$2"
    if [[ -n "${actual}" ]]; then
        echo "FAIL [${label}]: expected header to be absent, got '${actual}'" >&2
        exit 1
    fi
    echo "PASS [${label}]: (absent)"
}

echo "3. Running ingress security header assertions..."

# /admin (no upstream CSP -> default frame-ancestors 'self' + X-Frame-Options SAMEORIGIN)
H="$(fetch_headers "/admin")"
assert_eq "/admin CSP" "frame-ancestors 'self';" "$(get_header "${H}" "Content-Security-Policy")"
assert_eq "/admin X-Frame-Options" "SAMEORIGIN" "$(get_header "${H}" "X-Frame-Options")"
assert_empty "/admin Server stripped" "$(get_header "${H}" "Server")"
assert_eq "/admin X-Content-Type-Options" "nosniff" "$(get_header "${H}" "X-Content-Type-Options")"
assert_eq "/admin Referrer-Policy" "strict-origin-when-cross-origin" "$(get_header "${H}" "Referrer-Policy")"
assert_eq "/admin HSTS" "max-age=31536000; includeSubDomains; preload" "$(get_header "${H}" "Strict-Transport-Security")"

# /realms/... (Keycloak upstream CSP preserved)
H="$(fetch_headers "/realms/nextturn/protocol/openid-connect/auth")"
assert_eq "Keycloak realm CSP preserved" "frame-src 'self'; frame-ancestors 'self'; object-src 'none';" "$(get_header "${H}" "Content-Security-Policy")"
assert_eq "Keycloak realm X-Frame-Options" "SAMEORIGIN" "$(get_header "${H}" "X-Frame-Options")"

# /acme/tenant and /acme/counter (non-widget portals -> default frame-ancestors 'self' + X-Frame-Options SAMEORIGIN)
H="$(fetch_headers "/acme/tenant")"
assert_eq "/acme/tenant CSP" "frame-ancestors 'self';" "$(get_header "${H}" "Content-Security-Policy")"
assert_eq "/acme/tenant X-Frame-Options" "SAMEORIGIN" "$(get_header "${H}" "X-Frame-Options")"

H="$(fetch_headers "/acme/counter")"
assert_eq "/acme/counter CSP" "frame-ancestors 'self';" "$(get_header "${H}" "Content-Security-Policy")"
assert_eq "/acme/counter X-Frame-Options" "SAMEORIGIN" "$(get_header "${H}" "X-Frame-Options")"

# /acme/widget and /acme/widget/book (per-tenant widget CSP preserved, no X-Frame-Options)
H="$(fetch_headers "/acme/widget")"
assert_eq "/acme/widget CSP preserved" "frame-ancestors 'self' https://partner.example.com" "$(get_header "${H}" "Content-Security-Policy")"
assert_empty "/acme/widget X-Frame-Options omitted" "$(get_header "${H}" "X-Frame-Options")"

H="$(fetch_headers "/acme/widget/book")"
assert_eq "/acme/widget/book CSP preserved" "frame-ancestors 'self' https://partner.example.com" "$(get_header "${H}" "Content-Security-Policy")"
assert_empty "/acme/widget/book X-Frame-Options omitted" "$(get_header "${H}" "X-Frame-Options")"

# /acme/appointments/APT-123 (appointment confirmation CSP preserved, no X-Frame-Options)
H="$(fetch_headers "/acme/appointments/APT-123")"
assert_eq "/acme/appointments/APT-123 CSP preserved" "frame-ancestors 'self' https://partner.example.com" "$(get_header "${H}" "Content-Security-Policy")"
assert_empty "/acme/appointments/APT-123 X-Frame-Options omitted" "$(get_header "${H}" "X-Frame-Options")"

# /no-origins/widget (fail-closed self-only widget CSP preserved, no X-Frame-Options)
H="$(fetch_headers "/no-origins/widget")"
assert_eq "/no-origins/widget CSP preserved" "frame-ancestors 'self'" "$(get_header "${H}" "Content-Security-Policy")"
assert_empty "/no-origins/widget X-Frame-Options omitted" "$(get_header "${H}" "X-Frame-Options")"

echo "All Caddy security header regression checks passed!"
