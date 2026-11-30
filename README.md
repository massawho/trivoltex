# Trivoltex

Three-phase energy meter monitoring and reading ingestion built with Elixir, Phoenix, LiveView, and PostgreSQL.

Supports device management via LiveView and reading ingestion for SM-31W and SM-3W Lite Bidirecional energy meters.

## Prerequisites

- Docker & Docker Compose, **or**
- Elixir `1.20` (OTP 29) and PostgreSQL `17`

## Getting Started (Docker Compose)

1. Copy the example environment file and adjust values as needed:

   ```bash
   cp .env.example .env
   ```

2. Start PostgreSQL and the Phoenix application:

   ```bash
   docker compose up
   ```

3. Set up the database (in another terminal):

   ```bash
   docker compose exec app mix setup
   ```

4. Visit [`http://localhost:4000`](http://localhost:4000) (or the `APP_OUTSIDE_PORT` configured in `.env`).

## Getting Started (Local Mix)

Ensure PostgreSQL is running and accessible (see `config/dev.exs`), then run:

```bash
mix setup
mix phx.server
```

## Usage

### Web UI

- `/devices` — list, create, inspect, edit, and delete registered energy meter devices.

### Readings API

Devices submit readings via HTTP `POST`:

```http
POST /api/v1/readings
Content-Type: application/json

{
  "id": "device-ref",
  "pa": 120.5,
  "pb": 115.2,
  "pc": 118.0,
  "pt": 353.7,
  "uarms": 220.1,
  "ubrms": 221.0,
  "ucrms": 219.8,
  "freq": 60.0
}
```

- `id` must match an existing device's `ref`.
- Returns `201 Created` (`OK`) on success, or `422 Unprocessable Entity` on validation or device lookup errors.

## Testing & Verification

Run the full precommit check (compile with `--warnings-as-errors`, unused deps check, formatting, and test suite):

```bash
mix precommit
```

With Docker Compose:

```bash
docker compose exec app mix precommit
```

## Production Configuration

Production builds read runtime configuration from environment variables in `config/runtime.exs`:

| Variable | Required | Description |
| --- | --- | --- |
| `DATABASE_URL` | Yes | PostgreSQL connection URL (`ecto://USER:PASS@HOST/DATABASE`) |
| `SECRET_KEY_BASE` | Yes | Secret key base (`mix phx.gen.secret`) |
| `PHX_HOST` | No | Hostname or LAN IP used for URLs and LiveView origin checks (defaults to `localhost`) |
| `PORT` | No | HTTP listen port (defaults to `4000`) |
| `FORCE_SSL` | No | Set to `true` or `1` to enforce HTTPS redirects and HSTS (defaults to `false`) |
| `PHX_SCHEME` | No | URL scheme: defaults to `https` when `FORCE_SSL` is enabled, otherwise `http` |
| `PHX_URL_PORT` | No | External URL port: defaults to `443` for `https`, otherwise `PORT` |
| `PHX_SERVER` | No | Set to `true` to start the HTTP endpoint in releases (enabled by default in the release image) |
| `POOL_SIZE` | No | Database connection pool size (defaults to `10`) |
| `ECTO_IPV6` | No | Set to `true` or `1` to enable IPv6 for database connections |
| `DNS_CLUSTER_QUERY` | No | DNS query for clustering |

To run Ecto migrations inside a release container:

```bash
docker run --rm --env-file .env massawho/trivoltex bin/migrate
```

## License

This project is licensed under the [MIT License](LICENSE).

