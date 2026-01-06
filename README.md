# SRE Exercise - Rails + Postgres + Redis with Monitoring

This repo provisions a minimal "Hello World" Rails app backed by PostgreSQL and Redis, with Prometheus + Grafana monitoring and alerting.

## Prerequisites

- Docker + Docker Compose
- Bash

## Quick Start

1) Generate the Rails app scaffold:

```bash
./provision.sh
```

To re-provision, remove the app or use:

```bash
./provision.sh --force
```

2) Build and run the stack:

```bash
docker compose up --build
```

3) Verify:

- App: http://localhost:3000
- App metrics: http://localhost:3000/metrics
- Prometheus: http://localhost:9090
- Grafana: http://localhost:3001 (user: `admin`, password: `admin`)
- Alertmanager: http://localhost:9093

## What the provisioning script does

`provision.sh` uses a disposable Ruby container to generate a new Rails app, then:

- Adds Redis and Prometheus client gems
- Adds a `/metrics` endpoint via Rack middleware
- Configures Postgres and Redis via environment variables
- Adds a simple "Hello World" controller that checks DB and Redis connectivity
- Adds a minimal Dockerfile for the Rails app

## Monitoring setup

Prometheus scrapes:

- Rails app at `/metrics`
- Postgres via `postgres_exporter`
- Redis via `redis_exporter`

Grafana is provisioned with a Prometheus datasource.

## Alerting rules (summary)

Defined in `prometheus/alerts.yml`:

- `AppHighErrorRate`: 5xx errors > 2% for 5 minutes
- `AppHighLatencyP95`: p95 request latency > 1s for 10 minutes
- `PostgresDown`: `pg_up == 0` for 2 minutes
- `PostgresHighConnections`: connections > 80 for 10 minutes
- `RedisDown`: `redis_up == 0` for 2 minutes
- `RedisHighMemory`: memory usage > 90% (when maxmemory is set)

Alertmanager is configured with a simple logging receiver for local testing.

## Metrics to watch (performance & reliability)

Rails app:

- `http_server_requests_total` (request rate, error rate by `code`)
- `http_server_request_duration_seconds_bucket` (latency percentiles)
- `http_server_response_size_bytes` (payload growth)

PostgreSQL (from exporter):

- `pg_up` (availability)
- `pg_stat_activity_count` (connection usage / saturation)
- `pg_stat_database_xact_commit` / `pg_stat_database_xact_rollback` (transaction health)
- `pg_stat_database_blks_hit` and `pg_stat_database_blks_read` (cache hit ratio)

Redis (from exporter):

- `redis_up` (availability)
- `redis_connected_clients` (load)
- `redis_memory_used_bytes` (memory pressure)
- `redis_keyspace_hits` / `redis_keyspace_misses` (cache efficiency)
- `redis_commands_processed_total` (throughput)

Prometheus/Grafana:

- `up` for all targets (monitoring coverage)
- `prometheus_tsdb_head_series` (TSDB growth)
- `prometheus_rule_evaluation_failures_total` (alerting health)

## Notes

- The Rails app is intentionally minimal and uses Postgres + Redis via environment variables.
- `docker compose up --build` re-runs `bundle install` as needed.

## AI usage

I used Codex (GPT-5) to scaffold the provisioning script, Docker Compose stack, Prometheus/Grafana configs, and the documentation. I reviewed and adjusted the generated files for correctness and simplicity.

## Validation script

Run the validation script to verify endpoints, metrics, Prometheus targets, and basic error handling:

```bash
scripts/validate.sh
```

Optional overrides:

```bash
LOAD_SECONDS=60 scripts/validate.sh
APP_URL=http://localhost:3000 PROM_URL=http://localhost:9090 scripts/validate.sh
```

## Collaboration summary

We iterated through scrape and query issues (Rails host authorization, curl URL globbing, and Prometheus query timing), rebuilt the app when configuration changes required it, and added a reusable validation script to verify endpoints, metrics, and alerting. The README and provisioning script were updated so future runs follow the same working setup.
