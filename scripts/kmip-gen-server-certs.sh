#!/usr/bin/env sh
set -o errexit -o nounset

CERT_DIR="${PYKMIP_CERT_DIR:-/etc/pykmip/certs}"
DAYS="${PYKMIP_CERT_DAYS:-3650}"
CA_CN="${PYKMIP_CA_CN:-PyKMIP Root CA}"
CN="${PYKMIP_SERVER_CN:-pykmip-server}"
SANS="${PYKMIP_SERVER_SANS:-DNS:localhost,DNS:pykmip-server,IP:127.0.0.1}"

COUNTRY="${PYKMIP_SSL_COUNTRY:-}"
STATE="${PYKMIP_SSL_STATE:-}"
LOCALITY="${PYKMIP_SSL_LOCALITY:-}"
ORG="${PYKMIP_SSL_ORG:-}"
OU="${PYKMIP_SSL_OU:-}"
FORCE=0

usage() {
  cat <<EOF
Usage: kmip-gen-server-certs [OPTIONS]

Generate or customize the Root CA (ca.crt) and PyKMIP server TLS certificates.

Options:
  --cn <name>         Server Common Name (default: pykmip-server, env: PYKMIP_SERVER_CN)
  --ca-cn <name>      Root CA Common Name (default: PyKMIP Root CA, env: PYKMIP_CA_CN)
  --sans <list>       Comma-separated SANs (default: DNS:localhost,DNS:pykmip-server,IP:127.0.0.1, env: PYKMIP_SERVER_SANS)
  --country <code>    Subject Country (C) two-letter code (env: PYKMIP_SSL_COUNTRY)
  --state <state>     Subject State or Province (ST) (env: PYKMIP_SSL_STATE)
  --locality <city>   Subject Locality / City (L) (env: PYKMIP_SSL_LOCALITY)
  --org <org>         Subject Organization (O) (env: PYKMIP_SSL_ORG)
  --ou <unit>         Subject Organizational Unit (OU) (env: PYKMIP_SSL_OU)
  --days <days>       Certificate validity in days (default: 3650, env: PYKMIP_CERT_DAYS)
  --cert-dir <dir>    Output directory (default: /etc/pykmip/certs, env: PYKMIP_CERT_DIR)
  --force             Overwrite existing Root CA and server certificates
  --help              Show this help message
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --cn) CN="$2"; shift 2 ;;
    --ca-cn) CA_CN="$2"; shift 2 ;;
    --sans) SANS="$2"; shift 2 ;;
    --country) COUNTRY="$2"; shift 2 ;;
    --state) STATE="$2"; shift 2 ;;
    --locality) LOCALITY="$2"; shift 2 ;;
    --org) ORG="$2"; shift 2 ;;
    --ou) OU="$2"; shift 2 ;;
    --days) DAYS="$2"; shift 2 ;;
    --cert-dir) CERT_DIR="$2"; shift 2 ;;
    --force) FORCE=1; shift ;;
    --help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage; exit 1 ;;
  esac
done

build_subject() {
  cn_val="$1"
  subj=""
  [ -n "$COUNTRY" ] && subj="${subj}/C=${COUNTRY}"
  [ -n "$STATE" ] && subj="${subj}/ST=${STATE}"
  [ -n "$LOCALITY" ] && subj="${subj}/L=${LOCALITY}"
  [ -n "$ORG" ] && subj="${subj}/O=${ORG}"
  [ -n "$OU" ] && subj="${subj}/OU=${OU}"
  subj="${subj}/CN=${cn_val}"
  printf '%s' "$subj"
}

mkdir --parents "$CERT_DIR"

CA_KEY="$CERT_DIR/root_key.pem"
CA_CERT="$CERT_DIR/ca.crt"
CA_SRL="$CERT_DIR/ca.srl"
SERVER_KEY="$CERT_DIR/server_key.pem"
SERVER_CSR="$CERT_DIR/server.csr"
SERVER_CERT="$CERT_DIR/server_certificate.pem"
EXT_FILE="$CERT_DIR/server_ext.cnf"

CA_SUBJECT="$(build_subject "$CA_CN")"
SERVER_SUBJECT="$(build_subject "$CN")"

# 1. Generate Root CA if missing or --force is specified
if [ ! -f "$CA_CERT" ] || [ ! -f "$CA_KEY" ] || [ "$FORCE" -eq 1 ]; then
  echo "Generating Root CA in $CERT_DIR (Subject: $CA_SUBJECT)..."
  rm --force "$CA_SRL"
  openssl genrsa -out "$CA_KEY" 4096 2>/dev/null
  chmod u=rw,g=,o= "$CA_KEY"
  openssl req -x509 -new -nodes -key "$CA_KEY" -sha256 -days "$DAYS" \
    -subj "$CA_SUBJECT" \
    -addext "basicConstraints=critical,CA:TRUE" \
    -addext "keyUsage=critical,keyCertSign,cRLSign" \
    -out "$CA_CERT"
  chmod u=rw,g=r,o=r "$CA_CERT"
fi

# 2. Generate Server Key & CSR
echo "Generating server certificate (Subject: $SERVER_SUBJECT, SANs: $SANS)..."
openssl genrsa -out "$SERVER_KEY" 2048 2>/dev/null
chmod u=rw,g=,o= "$SERVER_KEY"

openssl req -new -key "$SERVER_KEY" \
  -subj "$SERVER_SUBJECT" \
  -out "$SERVER_CSR"

# 3. Sign Server Certificate with SAN extensions and persistent CA serial tracking
cat > "$EXT_FILE" <<EOF
basicConstraints = CA:FALSE
keyUsage = digitalSignature, keyEncipherment
extendedKeyUsage = serverAuth
subjectAltName = $SANS
EOF

if [ -f "$CA_SRL" ]; then
  openssl x509 -req -in "$SERVER_CSR" \
    -CA "$CA_CERT" -CAkey "$CA_KEY" -CAserial "$CA_SRL" \
    -out "$SERVER_CERT" -days "$DAYS" -sha256 \
    -extfile "$EXT_FILE" 2>/dev/null
else
  openssl x509 -req -in "$SERVER_CSR" \
    -CA "$CA_CERT" -CAkey "$CA_KEY" -CAcreateserial -CAserial "$CA_SRL" \
    -out "$SERVER_CERT" -days "$DAYS" -sha256 \
    -extfile "$EXT_FILE" 2>/dev/null
fi
chmod u=rw,g=r,o=r "$SERVER_CERT"
chmod u=rw,g=r,o=r "$CA_SRL"

rm --force "$SERVER_CSR" "$EXT_FILE"
echo "Server certificates generated successfully in $CERT_DIR."
