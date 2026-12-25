#!/usr/bin/env bash
# ==============================================================================
# NextTurn Relational Database Initialization Script
# Initialize schemas and grant permissions for Backend and Keycloak IAM using
# runtime environment variables (no hardcoded passwords).
# Target Engine: MySQL 8.4 LTS / 9.x
# ==============================================================================

set -euo pipefail

: "${MYSQL_ROOT_PASSWORD:?MYSQL_ROOT_PASSWORD must be set}"
: "${MYSQL_PASSWORD:?MYSQL_PASSWORD must be set}"
: "${KEYCLOAK_DB_PASSWORD:?KEYCLOAK_DB_PASSWORD must be set}"

MYSQL_USER="${MYSQL_USER:-nextturn}"
KEYCLOAK_DB_NAME="${KEYCLOAK_DB_NAME:-keycloak_iam}"
KEYCLOAK_DB_USER="${KEYCLOAK_DB_USER:-keycloak}"

validate_identifier() {
  local name="$1"
  local value="$2"
  if [[ ! "${value}" =~ ^[a-zA-Z0-9_]+$ ]]; then
    echo "Error: Invalid SQL identifier for ${name}: must match ^[a-zA-Z0-9_]+$" >&2
    exit 1
  fi
}

escape_sql_string() {
  local raw="$1"
  raw="${raw//\\/\\\\}"
  raw="${raw//\'/\'\'}"
  printf '%s' "${raw}"
}

validate_identifier "MYSQL_USER" "${MYSQL_USER}"
validate_identifier "KEYCLOAK_DB_NAME" "${KEYCLOAK_DB_NAME}"
validate_identifier "KEYCLOAK_DB_USER" "${KEYCLOAK_DB_USER}"

ESCAPED_MYSQL_PASSWORD="$(escape_sql_string "${MYSQL_PASSWORD}")"
ESCAPED_KEYCLOAK_DB_PASSWORD="$(escape_sql_string "${KEYCLOAK_DB_PASSWORD}")"

MYSQL_PWD="${MYSQL_ROOT_PASSWORD}" mysql -u root <<EOSQL
-- 1. Create Central Master Schema for NextTurn Core Platform Management
CREATE DATABASE IF NOT EXISTS \`nextturn_master\`
  CHARACTER SET utf8mb4
  COLLATE utf8mb4_0900_ai_ci;

-- 2. Create IAM Schema for Keycloak Authentication Server
CREATE DATABASE IF NOT EXISTS \`${KEYCLOAK_DB_NAME}\`
  CHARACTER SET utf8mb4
  COLLATE utf8mb4_0900_ai_ci;

-- 3. Dedicated User for Keycloak IAM
CREATE USER IF NOT EXISTS '${KEYCLOAK_DB_USER}'@'%' IDENTIFIED BY '${ESCAPED_KEYCLOAK_DB_PASSWORD}';
ALTER USER '${KEYCLOAK_DB_USER}'@'%' IDENTIFIED BY '${ESCAPED_KEYCLOAK_DB_PASSWORD}';
GRANT ALL PRIVILEGES ON \`${KEYCLOAK_DB_NAME}\`.* TO '${KEYCLOAK_DB_USER}'@'%';

-- 4. Dedicated User for NextTurn Application Backend
CREATE USER IF NOT EXISTS '${MYSQL_USER}'@'%' IDENTIFIED BY '${ESCAPED_MYSQL_PASSWORD}';
ALTER USER '${MYSQL_USER}'@'%' IDENTIFIED BY '${ESCAPED_MYSQL_PASSWORD}';

-- 4.1. Grant permission to create new schemas dynamically upon tenant onboarding
GRANT CREATE ON *.* TO '${MYSQL_USER}'@'%';

-- 4.2. Grant all privileges on the Central Master Schema
GRANT ALL PRIVILEGES ON \`nextturn_master\`.* TO '${MYSQL_USER}'@'%';

-- 4.3. Grant all privileges on all current and future tenant schemas
GRANT ALL PRIVILEGES ON \`tenant\_%\`.* TO '${MYSQL_USER}'@'%';

-- 5. Grant root permissions for internal container health checks and operations
GRANT ALL PRIVILEGES ON *.* TO 'root'@'%' WITH GRANT OPTION;

-- 6. Enable MySQL Event Scheduler for automated partition management
SET GLOBAL event_scheduler = ON;

FLUSH PRIVILEGES;
EOSQL
