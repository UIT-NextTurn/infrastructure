#!/usr/bin/env bash
# ==============================================================================
# NextTurn Keycloak - Local Development Demo User Seed Script
#
# WARNING: For LOCAL DEVELOPMENT ONLY. Never run in staging or production.
# This script is intentionally NOT mounted into the Keycloak container.
#
# Required environment variables:
#   KEYCLOAK_ADMIN_PASSWORD  - Master realm bootstrap admin password
#   DEV_USER_PASSWORD        - Temporary initial password for local demo accounts
#
# Optional environment variables:
#   KEYCLOAK_URL             - Default: http://localhost:8180
#   KEYCLOAK_REALM           - Default: nextturn
#   KEYCLOAK_ADMIN_USER      - Default: admin
#   KEYCLOAK_CLIENT_ID       - Default: nextturn-backend
# ==============================================================================

set -euo pipefail

KEYCLOAK_URL="${KEYCLOAK_URL:-http://localhost:8180}"
KEYCLOAK_REALM="${KEYCLOAK_REALM:-nextturn}"
KEYCLOAK_ADMIN_USER="${KEYCLOAK_ADMIN_USER:-admin}"
KEYCLOAK_CLIENT_ID="${KEYCLOAK_CLIENT_ID:-nextturn-backend}"

: "${KEYCLOAK_ADMIN_PASSWORD:?KEYCLOAK_ADMIN_PASSWORD must be set}"
: "${DEV_USER_PASSWORD:?DEV_USER_PASSWORD must be set (no hardcoded defaults)}"

command -v curl >/dev/null 2>&1 || { echo "Error: curl is required" >&2; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "Error: jq is required" >&2; exit 1; }

echo "Authenticating with Keycloak Admin API at ${KEYCLOAK_URL}..."
ADMIN_TOKEN=$(curl -fsS -X POST "${KEYCLOAK_URL}/realms/master/protocol/openid-connect/token" \
  -H "Content-Type: application/x-www-form-urlencoded" \
  --data-urlencode "grant_type=password" \
  --data-urlencode "client_id=admin-cli" \
  --data-urlencode "username=${KEYCLOAK_ADMIN_USER}" \
  --data-urlencode "password=${KEYCLOAK_ADMIN_PASSWORD}" \
  | jq -r '.access_token')

if [[ -z "${ADMIN_TOKEN}" || "${ADMIN_TOKEN}" == "null" ]]; then
  echo "Error: Failed to obtain Keycloak admin access token." >&2
  exit 1
fi

CLIENT_UUID=$(curl -fsS \
  -H "Authorization: Bearer ${ADMIN_TOKEN}" \
  "${KEYCLOAK_URL}/admin/realms/${KEYCLOAK_REALM}/clients?clientId=${KEYCLOAK_CLIENT_ID}" \
  | jq -r '.[0].id')

if [[ -z "${CLIENT_UUID}" || "${CLIENT_UUID}" == "null" ]]; then
  echo "Error: Client '${KEYCLOAK_CLIENT_ID}' not found in realm '${KEYCLOAK_REALM}'." >&2
  exit 1
fi

create_dev_user() {
  local username="$1"
  local email="$2"
  local first_name="$3"
  local last_name="$4"
  local tenant_code="$5"
  local client_role="$6"
  local realm_role="$7"

  local existing_id
  existing_id=$(curl -fsS \
    -H "Authorization: Bearer ${ADMIN_TOKEN}" \
    "${KEYCLOAK_URL}/admin/realms/${KEYCLOAK_REALM}/users?username=${username}&exact=true" \
    | jq -r '.[0].id // empty')

  local user_id="${existing_id}"
  if [[ -z "${user_id}" ]]; then
    local payload
    if [[ -n "${tenant_code}" ]]; then
      payload=$(jq -n \
        --arg username "${username}" \
        --arg email "${email}" \
        --arg firstName "${first_name}" \
        --arg lastName "${last_name}" \
        --arg tenantCode "${tenant_code}" \
        --arg password "${DEV_USER_PASSWORD}" \
        '{
          username: $username,
          email: $email,
          enabled: true,
          emailVerified: true,
          firstName: $firstName,
          lastName: $lastName,
          attributes: { tenant_code: [$tenantCode] },
          credentials: [{ type: "password", value: $password, temporary: true }],
          requiredActions: ["UPDATE_PASSWORD"]
        }')
    else
      payload=$(jq -n \
        --arg username "${username}" \
        --arg email "${email}" \
        --arg firstName "${first_name}" \
        --arg lastName "${last_name}" \
        --arg password "${DEV_USER_PASSWORD}" \
        '{
          username: $username,
          email: $email,
          enabled: true,
          emailVerified: true,
          firstName: $firstName,
          lastName: $lastName,
          credentials: [{ type: "password", value: $password, temporary: true }],
          requiredActions: ["UPDATE_PASSWORD"]
        }')
    fi

    curl -fsS -X POST "${KEYCLOAK_URL}/admin/realms/${KEYCLOAK_REALM}/users" \
      -H "Authorization: Bearer ${ADMIN_TOKEN}" \
      -H "Content-Type: application/json" \
      -d "${payload}" >/dev/null

    user_id=$(curl -fsS \
      -H "Authorization: Bearer ${ADMIN_TOKEN}" \
      "${KEYCLOAK_URL}/admin/realms/${KEYCLOAK_REALM}/users?username=${username}&exact=true" \
      | jq -r '.[0].id')
    echo "Created dev user '${username}' (temporary password; UPDATE_PASSWORD required)."
  else
    echo "Dev user '${username}' already exists; ensuring role mappings."
  fi

  if [[ -n "${client_role}" ]]; then
    local role_json
    role_json=$(curl -fsS \
      -H "Authorization: Bearer ${ADMIN_TOKEN}" \
      "${KEYCLOAK_URL}/admin/realms/${KEYCLOAK_REALM}/clients/${CLIENT_UUID}/roles/${client_role}")
    curl -fsS -X POST \
      "${KEYCLOAK_URL}/admin/realms/${KEYCLOAK_REALM}/users/${user_id}/role-mappings/clients/${CLIENT_UUID}" \
      -H "Authorization: Bearer ${ADMIN_TOKEN}" \
      -H "Content-Type: application/json" \
      -d "[${role_json}]" >/dev/null
  fi

  if [[ -n "${realm_role}" ]]; then
    local realm_role_json
    realm_role_json=$(curl -fsS \
      -H "Authorization: Bearer ${ADMIN_TOKEN}" \
      "${KEYCLOAK_URL}/admin/realms/${KEYCLOAK_REALM}/roles/${realm_role}")
    curl -fsS -X POST \
      "${KEYCLOAK_URL}/admin/realms/${KEYCLOAK_REALM}/users/${user_id}/role-mappings/realm" \
      -H "Authorization: Bearer ${ADMIN_TOKEN}" \
      -H "Content-Type: application/json" \
      -d "[${realm_role_json}]" >/dev/null
  fi
}

create_dev_user "superadmin"     "superadmin@nextturn.local" "Platform" "Superadmin" ""       "SUPERADMIN"    "ROLE_SUPERADMIN"
create_dev_user "admin-shop-b"   "admin@shop-b.com"          "Admin"    "Shop B"     "shop-b" "TENANT_ADMIN"  ""
create_dev_user "admin-spa-a"    "admin@spa-a.com"           "Admin"    "Spa A"      "spa-a"  "TENANT_ADMIN"  ""
create_dev_user "counter-shop-b" "counter@shop-b.com"        "Counter"  "Shop B"     "shop-b" "COUNTER_STAFF" ""
create_dev_user "counter-spa-a"  "counter@spa-a.com"         "Counter"  "Spa A"      "spa-a"  "COUNTER_STAFF" ""

echo "Local development demo users seeded successfully."
