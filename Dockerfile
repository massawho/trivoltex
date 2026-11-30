# ── Base Elixir toolchain ──────────────────────────────────────────────────────
FROM elixir:1.20-otp-29-slim AS base

WORKDIR /app

RUN apt-get update && apt-get install -y --no-install-recommends \
    git curl make gcc unzip ca-certificates && \
    mix local.hex 2.6.0 --force && \
    mix local.rebar --force && \
    rm -rf /var/lib/apt/lists/*

# ── Dev tooling ────────────────────────────────────────────────────────────────
FROM base AS dev

RUN apt-get update && apt-get install -y --no-install-recommends \
    inotify-tools && \
    rm -rf /var/lib/apt/lists/*

COPY mix.exs mix.lock ./
RUN HEX_HTTP_CONCURRENCY=1 HEX_HTTP_TIMEOUT=120 mix deps.get

# Compile-time config only. `config/runtime.exs` is deliberately NOT copied here
# so runtime-config edits do not invalidate dependency layers below.
COPY config/config.exs config/dev.exs config/test.exs config/prod.exs config/

RUN mix deps.compile
RUN MIX_ENV=test mix deps.compile

ARG UID=1000
ARG GID=1000

# Non-root user matching the host UID/GID, so files written to the bind mount
# stay owned by you and Mix has a writable HOME (~/.mix, ~/.hex, ~/.cache).
RUN groupadd -g ${GID} app && \
    useradd -m -u ${UID} -g ${GID} -s /bin/bash app && \
    mkdir -p /app && chown app:app /app

USER app
WORKDIR /app

RUN mix local.hex 2.6.0 --force && \
    mix local.rebar --force

CMD ["mix", "phx.server"]

# ── Assets ─────────────────────────────────────────────────────────────────────
# Built natively on $BUILDPLATFORM because Tailwind CSS v4 does not ship a
# linux/arm/v7 standalone binary, and compiled static assets are arch-agnostic.
FROM --platform=$BUILDPLATFORM elixir:1.20-otp-29-slim AS assets

WORKDIR /app

ENV MIX_ENV=prod

RUN apt-get update && apt-get install -y --no-install-recommends \
    git curl make gcc unzip ca-certificates && \
    mix local.hex 2.6.0 --force && \
    mix local.rebar --force && \
    rm -rf /var/lib/apt/lists/*

COPY mix.exs mix.lock ./
RUN HEX_HTTP_CONCURRENCY=1 HEX_HTTP_TIMEOUT=120 mix deps.get --only prod

COPY config/config.exs config/prod.exs config/
RUN mix deps.compile

COPY . .

RUN mix compile && mix assets.deploy

# ── Mix release ────────────────────────────────────────────────────────────────
# Keyed on mix.exs/mix.lock and compile-time prod config only so source-only
# commits reuse dependency layers and dev/test deps (like lazy_html) are never
# fetched or compiled in release builds.
FROM base AS release

ENV MIX_ENV=prod

COPY mix.exs mix.lock ./
RUN HEX_HTTP_CONCURRENCY=1 HEX_HTTP_TIMEOUT=120 mix deps.get --only prod

COPY config/config.exs config/prod.exs config/
RUN mix deps.compile

COPY . .
COPY --from=assets /app/priv/static priv/static

RUN mix compile && mix release

# ── Prepare release image ──────────────────────────────────────────────────────
FROM debian:trixie-slim AS app

RUN apt-get update && apt-get install -y --no-install-recommends \
    libstdc++6 openssl libncurses6 locales ca-certificates && \
    sed -i '/en_US.UTF-8/s/^# //g' /etc/locale.gen && \
    locale-gen && \
    apt-get clean autoclean && \
    apt-get autoremove --yes && \
    rm -rf /var/lib/{apt,dpkg,cache,log}/

WORKDIR /app

RUN chown 1000:1000 /app

ENV LANG=en_US.UTF-8 \
    LANGUAGE=en_US:en \
    LC_ALL=en_US.UTF-8 \
    HOME=/app \
    PHX_SERVER=true

USER 1000:1000

COPY --from=release --chown=1000:1000 /app/_build/prod/rel/trivoltex ./

CMD ["bin/server"]
