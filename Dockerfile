FROM elixir:1.20-otp-29-slim AS deps

WORKDIR /app

RUN apt-get update && apt-get install -y \
    inotify-tools git curl make gcc \
    unzip ca-certificates && \
    rm -rf /var/lib/apt/lists/*

FROM deps as dev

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

# MIX RELEASE
FROM deps AS release

ENV MIX_ENV=prod

COPY --from=build /root/.mix /root/.mix
COPY --from=build /app /app

WORKDIR /app

RUN mix compile &&\
    mix phx.digest &&\
    mix release

# PREPARE RELEASE IMAGE
FROM debian:buster-slim AS app

RUN apt-get update && apt-get install -y openssl &&\
    apt-get clean autoclean &&\
    apt-get autoremove --yes &&\
    rm -rf /var/lib/{apt,dpkg,cache,log}/

WORKDIR /app

RUN chown 1000:1000 /app

USER 1000:1000

COPY --from=release --chown=1000:1000 /app/_build/prod/rel/ebm ./

ENV HOME=/app

CMD ["bin/ebm", "start"]

