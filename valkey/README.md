# Valkey Cache & Real-Time Queue Store

This directory contains the Docker Compose stack for **Valkey** (the high-performance, open-source drop-in replacement fork of Redis supported by the Linux Foundation).

In NextTurn, Valkey is used for:
- Real-time queue ticketing numbers and counter state caching.
- Rapid distributed locks to avoid race conditions during ticket issuing.
- WebSocket session tracking and ticket rate limiting.
- Authentication token blocklists.

---

## 📁 Directory Structure

```text
valkey/
├── docker-compose.yml          # Valkey service orchestration (internal network only, mandatory auth)
├── docker-compose.override.yml # Optional local dev override binding 127.0.0.1:6379
├── .env.example                # Template for Valkey configuration
├── .env                        # Local active secrets (ignored by Git)
└── README.md                   # Documentation and operational cheatsheet
```

---

## 🔐 Key Features

- **Standard Compatibility**: Fully wire-compatible with Redis 7.2+ protocol and Spring Data Redis (`Lettuce` / `Jedis`).
- **Mandatory Authentication**: Refuses to start unless `VALKEY_PASSWORD` is set to a non-empty secret (`--requirepass`) and authenticates healthchecks via `REDISCLI_AUTH`.
- **Internal-Only by Default**: Does not publish port `6379` on host interfaces in `docker-compose.yml`; use `docker-compose.override.yml` for loopback-only (`127.0.0.1`) host debugging.
- **Data Persistence**: Configured with AOF (Append-Only File) persistence (`--appendonly yes`).
- **Isolated Stack**: Runs as an independent compose stack attached to `nextturn-network`.

---

## 🚀 Quickstart

### 1. Ensure Shared Network Exists
Ensure the common bridge network `nextturn-network` is created (only needed once):
```bash
docker network create nextturn-network
```

### 2. Configure Environment Variables
If `.env` does not exist, copy from the template and set a strong `VALKEY_PASSWORD` (required):
```bash
cp .env.example .env
```

### 3. Start Valkey Stack
From the `infrastructure/` root (internal `nextturn-network` only, no host port published):
```bash
docker compose -f valkey/docker-compose.yml up -d
```
For local host development (when running Spring Boot directly on the host machine), include the loopback-only override (`127.0.0.1:6379`):
```bash
docker compose -f valkey/docker-compose.yml -f valkey/docker-compose.override.yml up -d
```
*(Running `docker compose up -d` from inside `infrastructure/valkey/` automatically merges `docker-compose.override.yml` and binds only to `127.0.0.1`.)*

### 4. Verify Connection via CLI
Test the container health and ping Valkey (uses `REDISCLI_AUTH` from the container environment):
```bash
docker exec -it nextturn-valkey valkey-cli ping
```
*(Should return `PONG`; an unauthenticated call with `REDISCLI_AUTH=""` returns `NOAUTH Authentication required.`)*

To open the interactive CLI from `infrastructure/`:
```bash
make cli-valkey
```

### 5. Stop the Services
```bash
docker compose down
```
*(To also remove the persistent data volume, add `-v`)*.

---

## ☕ Spring Boot Integration (`application.yml`)

To connect NextTurn Spring Boot backend to Valkey:

```yaml
valkey:
  host: ${VALKEY_HOST:localhost}
  port: ${VALKEY_PORT:6379}
  password: ${VALKEY_PASSWORD:}
```

When running backend inside Docker on `nextturn-network`, set `VALKEY_HOST=nextturn-valkey` and `VALKEY_PASSWORD` to match `valkey/.env`. When running on the host machine during local development, start Valkey with `docker-compose.override.yml` and connect via `127.0.0.1:6379` with `VALKEY_PASSWORD`.
