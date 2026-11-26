# docker-pykmip

A lightweight, multi-stage Docker image for running a [PyKMIP](https://pykmip.readthedocs.io)
Key Management Interoperability Protocol (KMIP) server built with `uv` on Debian
Trixie Slim.

## Features

- **Minimal Footprint:** Multi-stage build using `ghcr.io/astral-sh/uv` for dependency
  installation and `python:3.12-slim-trixie` at runtime (~120 MB).
- **Dynamic UID/GID Mapping:** Runs as an unprivileged `pykmip` user configurable
  at runtime via `PUID` and `PGID`.
- **Container-Native Logging:** Streams PyKMIP's rotating log output directly to
  container `stdout` so `docker logs` works out of the box without filling disk
  space.
- **Zero-Config Bootstrapping:** Automatically seeds `/etc/pykmip/server.conf`,
  generates an OpenSSL 3 compliant 4096-bit Root CA (`ca.crt`) and SAN-enabled
  server TLS certificate on first start, and enforces PyKMIP's secure built-in
  `ALLOW_OWNER` default operation policy.
- **Built-In Certificate Management CLI:** Includes `kmip-gen-server-certs` and
  `kmip-gen-client-cert` utilities with persistent serial tracking (`ca.srl`) and
  `.tar.gz` client bundle packaging.

## Quick Start

### 1. Build the Image

```bash
docker build --tag ghcr.io/blake/docker-pykmip:latest .
```

### 2. Start the Container with Docker Compose

Create a `compose.yaml` file:

```yaml
---
services:
  pykmip:
    container_name: pykmip
    image: ghcr.io/blake/docker-pykmip:latest
    restart: unless-stopped
    environment:
      PUID: 1001
      PGID: 1001
      PYKMIP_SERVER_SANS: DNS:localhost,DNS:pykmip-server,DNS:pykmip-server.home.arpa,IP:127.0.0.1,IP:192.0.2.5
    cap_drop:
      - ALL
    cap_add:
      - CHOWN
      - DAC_OVERRIDE
      - FOWNER
      - SETGID
      - SETUID
    ports:
      - published: 5696
        target: 5696
        protocol: tcp
    volumes:
      - type: volume
        source: pykmip-config
        target: /etc/pykmip
      - type: volume
        source: pykmip-data
        target: /var/lib/pykmip

volumes:
  pykmip-config:
    driver: local
    driver_opts:
      type: none
      o: bind
      device: /path/to/encrypted/directory/config
  pykmip-data:
    driver: local
    driver_opts:
      type: none
      o: bind
      device: /path/to/encrypted/directory/data
```

Start the stack and verify initialization:

```bash
docker compose up --detach
docker compose logs --follow
```

On first startup, the container performs the following tasks:

1. Maps the internal `pykmip` user to `PUID:PGID` (`1001:1001`).
1. Copies the default configuration to `/etc/pykmip/server.conf` and applies any
   `PYKMIP_*` environment overrides.
1. Generates `/etc/pykmip/certs/ca.crt`, `root_key.pem`, `server_certificate.pem`,
   `server_key.pem`, and `ca.srl`.
1. Initializes the SQLite key database at `/var/lib/pykmip/pykmip.db`.

## First-Time Client Setup (e.g., Synology DSM)

PyKMIP requires mutual TLS (mTLS). Each client must present a certificate signed
by`/etc/pykmip/certs/ca.crt`.

### 1. Issue a Client Certificate Bundle

Run `kmip-gen-client-cert` inside the container as the `pykmip` user:

```bash
docker exec --user pykmip pykmip kmip-gen-client-cert \
  --name nas1 \
  --sans "DNS:nas1,DNS:nas1.home.arpa,IP:192.0.2.10"
```

This creates `/etc/pykmip/certs/clients/nas1.tar.gz` containing:

- `nas1_certificate.pem` (Client certificate with `clientAuth` EKU)
- `nas1_key.pem` (2048-bit RSA private key)
- `ca.crt` (Root CA certificate)

### 2. Extract the Bundle to Your Workstation

```bash
docker cp pykmip:/etc/pykmip/certs/clients/nas1.tar.gz .
tar --extract --gzip --file=nas1.tar.gz
```

### 3. Verify Connectivity with `curl`

```bash
curl --cert nas1_certificate.pem \
  --key nas1_key.pem \
  --cacert ca.crt \
  https://192.0.2.5:5696 --verbose
```

### 4. Configure Synology DSM

1. Open **Control Panel > Security > Certificate** and click **Add > Add a new
   certificate > Import certificate**.
1. Upload the following files:
   - **Private key:** `nas1_key.pem`
   - **Certificate:** `nas1_certificate.pem`
   - **Intermediate certificate:** `ca.crt`
1. Click **Settings** in the Certificate panel and assign the imported `nas1`
   certificate to the **KMIP** service.
1. Open **Storage Manager > Global Settings > KMIP Server**, enter your server
   IP/hostname (`192.0.2.5`) and port (`5696`), and apply.

## Certificate Management and Renewal

### Inspecting Certificate Expiration Dates

Check when your Root CA, server certificate, or client certificates expire:

```bash
docker exec pykmip openssl x509 -in /etc/pykmip/certs/ca.crt -noout -subject -dates
docker exec pykmip openssl x509 -in /etc/pykmip/certs/server_certificate.pem -noout -subject -ext subjectAltName -dates
```

### Renewing or Customizing the Server Certificate (Keeping the Existing Root CA)

When `server_certificate.pem` is approaching expiration (or when you need to add
new DNS names or IP addresses to its SANs), re-run `kmip-gen-server-certs` **without**
`--force`. It preserves your existing `ca.crt` and `root_key.pem`, increments `ca.srl`,
and issues a new server certificate so existing clients do not need to be reconfigured:

```bash
docker exec --user pykmip pykmip kmip-gen-server-certs \
  --cn "pykmip-server" \
  --sans "DNS:localhost,DNS:pykmip-server,DNS:pykmip-server.home.arpa,IP:127.0.0.1,IP:192.0.2.5"

docker restart pykmip
```

### Renewing a Client Certificate

Re-run `kmip-gen-client-cert` with the exact same `--name` (Common Name). Because
PyKMIP enforces `ALLOW_OWNER` by matching the client certificate's Subject DN,
keeping the same `--name` and Subject attributes preserves the client's ownership
of its existing encryption keys in `pykmip.db`:

```bash
docker exec --user pykmip pykmip kmip-gen-client-cert \
  --name nas1 \
  --sans "DNS:nas1,DNS:nas1.home.arpa,IP:192.0.2.10"
```

Extract the new `<name>.tar.gz` archive and re-import it on the client device.

### Rotating the Root CA (`--force`)

If `ca.crt` itself is expiring or compromised, pass `--force` to regenerate the
Root CA, reset `ca.srl`, and issue a new server certificate:

```bash
docker exec --user pykmip pykmip kmip-gen-server-certs \
  --force \
  --sans "DNS:localhost,DNS:pykmip-server,DNS:pykmip-server.home.arpa,IP:127.0.0.1,IP:192.0.2.5"

docker restart pykmip
```

> **Warning:** Rotating the Root CA invalidates all existing client certificates.
You must re-issue every client certificate with `kmip-gen-client-cert` and update
`ca.crt` on all clients.

## Configuration and Environment Variables

### Container and User Settings

| Variable | Default | Description |
| :--- | :--- | :--- |
| `PUID` | `1000` | UID assigned to the runtime `pykmip` user |
| `PGID` | `1000` | GID assigned to the runtime `pykmip` group |
| `PYKMIP_CONFIG` | `/etc/pykmip/server.conf` | Path to the PyKMIP configuration file |
| `PYKMIP_LOG` | `/var/log/pykmip/server.log` | Path to the rotating log file streamed to `stdout` |

### `server.conf` Overrides

On container startup, any of the following variables will overwrite the corresponding
key in `server.conf` (provided `server.conf` is mounted read-write):

| Variable | `server.conf` Key | Default |
| :--- | :--- | :--- |
| `PYKMIP_HOSTNAME` | `hostname` | `0.0.0.0` |
| `PYKMIP_PORT` | `port` | `5696` |
| `PYKMIP_CERT_DIR` | *(base cert directory)* | `/etc/pykmip/certs` |
| `PYKMIP_CERTIFICATE_PATH` | `certificate_path` | `/etc/pykmip/certs/server_certificate.pem` |
| `PYKMIP_KEY_PATH` | `key_path` | `/etc/pykmip/certs/server_key.pem` |
| `PYKMIP_CA_PATH` | `ca_path` | `/etc/pykmip/certs/ca.crt` |
| `PYKMIP_AUTH_SUITE` | `auth_suite` | `TLS1.2` |
| `PYKMIP_POLICY_PATH` | `policy_path` | `/etc/pykmip/policies` |
| `PYKMIP_ENABLE_TLS_CLIENT_AUTH` | `enable_tls_client_auth` | `True` |
| `PYKMIP_TLS_CIPHER_SUITES` | `tls_cipher_suites` | `TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384` |
| `PYKMIP_LOGGING_LEVEL` | `logging_level` | `INFO` |
| `PYKMIP_DATABASE_PATH` | `database_path` | `/var/lib/pykmip/pykmip.db` |

### Certificate Generation Defaults

| Variable | Default | Description |
| :--- | :--- | :--- |
| `PYKMIP_CA_CN` | `PyKMIP Root CA` | Common Name for the generated Root CA |
| `PYKMIP_SERVER_CN` | `pykmip-server` | Common Name for the server certificate |
| `PYKMIP_SERVER_SANS` | `DNS:localhost,DNS:pykmip-server,IP:127.0.0.1` | Comma-separated Subject Alternative Names for the server certificate |
| `PYKMIP_CERT_DAYS` | `3650` | Validity period (in days) for newly generated certificates |
| `PYKMIP_CLIENT_OUT_DIR` | `/etc/pykmip/certs/clients` | Output directory for client `.tar.gz` bundles |
| `PYKMIP_SSL_COUNTRY` | *(unset)* | Optional Subject Country (`C`) two-letter code |
| `PYKMIP_SSL_STATE` | *(unset)* | Optional Subject State/Province (`ST`) |
| `PYKMIP_SSL_LOCALITY` | *(unset)* | Optional Subject Locality/City (`L`) |
| `PYKMIP_SSL_ORG` | *(unset)* | Optional Subject Organization (`O`) |
| `PYKMIP_SSL_OU` | *(unset)* | Optional Subject Organizational Unit (`OU`) |

## Backup and Disaster Recovery

To back up your KMIP server state, back up both Docker volumes:

1. **`pykmip-data` (`/var/lib/pykmip/pykmip.db`):** Contains all managed cryptographic
   keys and objects. Losing this database makes encrypted client volumes unrecoverable.
2. **`pykmip-config` (`/etc/pykmip/`):** Contains `server.conf`, `ca.crt`, `root_key.pem`,
   `ca.srl`, and server/client certificates.
