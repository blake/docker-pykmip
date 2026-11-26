#!/usr/bin/env sh
# Copyright (c) 2026 Blake Covarrubias
#
# This software is released under the MIT License.
# https://opensource.org/licenses/MIT

# Exit immediately if a pipeline returns a non-zero status
# and treat unset variables as an error when performing parameter expansion
set -o errexit -o nounset

PUID="${PUID:-1000}"
PGID="${PGID:-1000}"

# 1. If starting as root, adjust pykmip UID/GID, fix permissions, and drop privileges
if [ "$(id --user)" = "0" ]; then
  if [ "$(id --group pykmip)" != "$PGID" ]; then
    groupmod --non-unique --gid "$PGID" pykmip
  fi
  if [ "$(id --user pykmip)" != "$PUID" ]; then
    usermod --non-unique --uid "$PUID" pykmip
  fi

  mkdir --parents /etc/pykmip/policies /var/log/pykmip /var/lib/pykmip
  chown --recursive "${PUID}:${PGID}" /var/log/pykmip /var/lib/pykmip /home/pykmip

  if [ -w /etc/pykmip ]; then
    chown --recursive "${PUID}:${PGID}" /etc/pykmip
  fi

  exec gosu pykmip "$0" "$@"
fi

# --- Everything below runs as the unprivileged 'pykmip' user ---

# Resolve paths with defaults
CONFIG_PATH="${PYKMIP_CONFIG:-/etc/pykmip/server.conf}"
DEFAULT_CONFIG="/usr/local/share/pykmip/server.conf.default"
LOG_PATH="${PYKMIP_LOG:-/var/log/pykmip/server.log}"
CERT_DIR="${PYKMIP_CERT_DIR:-/etc/pykmip/certs}"
POLICY_DIR="${PYKMIP_POLICY_PATH:-/etc/pykmip/policies}"

SERVER_CERT="${PYKMIP_CERTIFICATE_PATH:-$CERT_DIR/server_certificate.pem}"
SERVER_KEY="${PYKMIP_KEY_PATH:-$CERT_DIR/server_key.pem}"
CA_CERT="${PYKMIP_CA_PATH:-$CERT_DIR/ca.crt}"
DB_PATH="${PYKMIP_DATABASE_PATH:-/var/lib/pykmip/pykmip.db}"
DATA_DIR="$(dirname "$DB_PATH")"

# 2. Verify data directory is writable
if [ ! -w "$DATA_DIR" ]; then
  echo "ERROR: $DATA_DIR is not writable by $(id --user):$(id --group)." >&2
  echo "Ensure the mounted volume is owned by UID=$(id --user) and GID=$(id --group)." >&2
  exit 1
fi

# 3. Seed or stage configuration file
if [ ! -f "$CONFIG_PATH" ]; then
  if [ -w "$(dirname "$CONFIG_PATH")" ]; then
    echo "No config found at $CONFIG_PATH; seeding default configuration."
    cp "$DEFAULT_CONFIG" "$CONFIG_PATH"
  else
    echo "Config directory is read-only; staging runtime config in /tmp/server.conf."
    cp "$DEFAULT_CONFIG" "/tmp/server.conf"
    CONFIG_PATH="/tmp/server.conf"
  fi
fi

# 4. Ensure policy directory exists (PyKMIP uses its secure built-in ALLOW_OWNER default when empty)
mkdir --parents "$POLICY_DIR" 2>/dev/null || true

# 5. Apply environment variable overrides if the config file is writable
if [ -w "$CONFIG_PATH" ]; then
  apply_override() {
    key="$1"
    val="$2"
    if [ -n "$val" ]; then
      if grep --quiet "^${key}=" "$CONFIG_PATH"; then
        sed --in-place "s|^${key}=.*|${key}=${val}|" "$CONFIG_PATH"
      else
        echo "${key}=${val}" >> "$CONFIG_PATH"
      fi
    fi
  }

  apply_override "hostname" "${PYKMIP_HOSTNAME:-}"
  apply_override "port" "${PYKMIP_PORT:-}"
  apply_override "certificate_path" "$SERVER_CERT"
  apply_override "key_path" "$SERVER_KEY"
  apply_override "ca_path" "$CA_CERT"
  apply_override "auth_suite" "${PYKMIP_AUTH_SUITE:-}"
  apply_override "policy_path" "$POLICY_DIR"
  apply_override "enable_tls_client_auth" "${PYKMIP_ENABLE_TLS_CLIENT_AUTH:-}"
  apply_override "tls_cipher_suites" "${PYKMIP_TLS_CIPHER_SUITES:-}"
  apply_override "logging_level" "${PYKMIP_LOGGING_LEVEL:-}"
  apply_override "database_path" "$DB_PATH"
fi

# 6. Auto-generate TLS certificates if missing and cert directory is writable
if [ ! -f "$SERVER_CERT" ] || [ ! -f "$SERVER_KEY" ] || [ ! -f "$CA_CERT" ]; then
  if mkdir --parents "$CERT_DIR" 2>/dev/null && [ -w "$CERT_DIR" ]; then
    echo "TLS certificates missing; generating default Root CA (ca.crt) and server certificates..."
    kmip-gen-server-certs --cert-dir "$CERT_DIR"
  else
    echo "ERROR: TLS certificates not found and $CERT_DIR is not writable." >&2
    exit 1
  fi
fi

# 7. Stream logs to container stdout and launch PyKMIP as PID 1
mkdir --parents "$(dirname "$LOG_PATH")"
touch "$LOG_PATH"

tail --lines=0 --follow=name --pid $$ --retry "$LOG_PATH" &

exec pykmip-server \
    --config_path="${CONFIG_PATH}" \
    --log_path="${LOG_PATH}" "$@"
