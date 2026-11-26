# Stage 1: Build environment with uv
FROM ghcr.io/astral-sh/uv:python3.12-trixie-slim AS builder

# Compile bytecode for faster container startup and copy instead of symlink
ENV UV_COMPILE_BYTECODE=1 \
    UV_LINK_MODE=copy

# Create a standalone virtual environment and install pykmip
RUN uv venv /opt/venv && \
    uv pip install --python /opt/venv/bin/python --no-cache pykmip

# Stage 2: Minimal runtime image
FROM python:3.12-slim-trixie

# Install openssl for cert generation and gosu for privilege dropping
# hadolint ignore=DL3008
RUN apt-get update && \
  apt-get install --yes --no-install-recommends openssl gosu && \
  rm --recursive --force /var/lib/apt/lists/*

# Copy only the pre-built virtual environment from the builder stage
COPY --from=builder /opt/venv /opt/venv
COPY --chmod=755 scripts/entrypoint.sh /usr/local/bin/entrypoint.sh
COPY --chmod=755 scripts/kmip-gen-server-certs.sh /usr/local/bin/kmip-gen-server-certs
COPY --chmod=755 scripts/kmip-gen-client-cert.sh /usr/local/bin/kmip-gen-client-cert
COPY defaults/server.conf.default /usr/local/share/pykmip/server.conf.default

# Add the virtual environment to PATH so pykmip-server runs directly
ENV PATH="/opt/venv/bin:$PATH" \
    PYTHONUNBUFFERED=1 \
    PUID=1000 \
    PGID=1000

# Create default pykmip user/group (UID/GID adjusted dynamically in entrypoint.sh)
RUN groupadd --gid 1000 pykmip && \
    useradd --create-home \
      --no-log-init \
      --gid 1000 \
      --uid 1000 \
      --shell /bin/bash \
      pykmip && \
    mkdir --parents /etc/pykmip/policies /var/log/pykmip /var/lib/pykmip && \
    chown --recursive pykmip:pykmip /etc/pykmip /var/log/pykmip /var/lib/pykmip

WORKDIR /var/lib/pykmip

# Expose config and persistent SQLite database directories as volumes
VOLUME ["/etc/pykmip", "/var/lib/pykmip"]

# Default KMIP port
EXPOSE 5696/tcp

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]

LABEL maintainer="Blake Covarrubias <blake@covarrubi.as>" \
  org.opencontainers.image.authors="Blake Covarrubias <blake@covarrubi.as>" \
  org.opencontainers.image.licenses="MIT" \
  org.opencontainers.image.source="git@github.com:blake/docker-pykmip" \
  org.opencontainers.image.title="docker-pykmip" \
  org.opencontainers.image.url="https://github.com/blake/docker-pykmip" \
  org.opencontainers.image.vendor="Blake Covarrubias"
