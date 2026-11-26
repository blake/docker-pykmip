#!/usr/bin/env sh
set -o errexit -o nounset

CERT_DIR="${PYKMIP_CERT_DIR:-/etc/pykmip/certs}"
OUT_DIR="${PYKMIP_CLIENT_OUT_DIR:-$CERT_DIR/clients}"
DAYS="${PYKMIP_CERT_DAYS:-3650}"

COUNTRY="${PYKMIP_SSL_COUNTRY:-}"
STATE="${PYKMIP_SSL_STATE:-}"
LOCALITY="${PYKMIP_SSL_LOCALITY:-}"
ORG="${PYKMIP_SSL_ORG:-}"
OU="${PYKMIP_SSL_OU:-}"

CLIENT_NAME=""
CLIENT_SANS=""
KEEP_FILES=0

usage() {
  cat <<EOF
Usage: kmip-gen-client-cert --name <client-name> [OPTIONS]

Generate a client TLS key and certificate signed by ca.crt and package them into a tar archive.

Options:
  --name <name>       Client identifier / Common Name (required)
  --sans <list>       Comma-separated SANs (default: DNS:<name>)
  --country <code>    Subject Country (C) two-letter code (env: PYKMIP_SSL_COUNTRY)
  --state <state>     Subject State or Province (ST) (env: PYKMIP_SSL_STATE)
  --locality <city>   Subject Locality / City (L) (env: PYKMIP_SSL_LOCALITY)
  --org <org>         Subject Organization (O) (env: PYKMIP_SSL_ORG)
  --ou <unit>         Subject Organizational Unit (OU) (env: PYKMIP_SSL_OU)
  --out-dir <dir>     Output directory (default: /etc/pykmip/certs/clients, env: PYKMIP_CLIENT_OUT_DIR)
  --cert-dir <dir>    Directory containing ca.crt and root_key.pem (env: PYKMIP_CERT_DIR)
  --days <days>       Certificate validity in days (default: 3650, env: PYKMIP_CERT_DAYS)
  --keep-files      Also keep individual .pem/.crt files alongside the tar archive
  --help              Show this help message
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --name) CLIENT_NAME="$2"; shift 2 ;;
    --sans) CLIENT_SANS="$2"; shift 2 ;;
    --country) COUNTRY="$2"; shift 2 ;;
    --state) STATE="$2"; shift 2 ;;
    --locality) LOCALITY="$2"; shift 2 ;;
    --org) ORG="$2"; shift 2 ;;
    --ou) OU="$2"; shift 2 ;;
    --out-dir) OUT_DIR="$2"; shift 2 ;;
    --cert-dir) CERT_DIR="$2"; shift 2 ;;
    --days) DAYS="$2"; shift 2 ;;
    --keep-files) KEEP_FILES=1; shift ;;
    --help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage; exit 1 ;;
  esac
done

if [ -z "$CLIENT_NAME" ]; then
  echo "ERROR: --name is required." >&2
  usage
  exit 1
fi

if [ -z "$CLIENT_SANS" ]; then
  CLIENT_SANS="DNS:$CLIENT_NAME"
fi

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

CA_KEY="$CERT_DIR/root_key.pem"
CA_CERT="$CERT_DIR/ca.crt"
CA_SRL="$CERT_DIR/ca.srl"

if [ ! -f "$CA_KEY" ] || [ ! -f "$CA_CERT" ]; then
  echo "ERROR: Root CA (ca.crt / root_key.pem) not found in $CERT_DIR. Run kmip-gen-server-certs first." >&2
  exit 1
fi

mkdir --parents "$OUT_DIR"

STAGE_DIR="$(mktemp --directory)"
trap 'rm --recursive --force "$STAGE_DIR"' EXIT

CLIENT_KEY="$STAGE_DIR/${CLIENT_NAME}_key.pem"
CLIENT_CSR="$STAGE_DIR/${CLIENT_NAME}.csr"
CLIENT_CERT="$STAGE_DIR/${CLIENT_NAME}_certificate.pem"
EXT_FILE="$STAGE_DIR/${CLIENT_NAME}_ext.cnf"
ARCHIVE_PATH="$OUT_DIR/${CLIENT_NAME}.tar.gz"
CLIENT_SUBJECT="$(build_subject "$CLIENT_NAME")"

openssl genrsa -out "$CLIENT_KEY" 2048 2>/dev/null
chmod u=rw,g=,o= "$CLIENT_KEY"

openssl req -new -key "$CLIENT_KEY" \
  -subj "$CLIENT_SUBJECT" \
  -out "$CLIENT_CSR"

cat > "$EXT_FILE" <<EOF
basicConstraints = CA:FALSE
keyUsage = digitalSignature, keyEncipherment
extendedKeyUsage = clientAuth
subjectAltName = $CLIENT_SANS
EOF

if [ -f "$CA_SRL" ]; then
  openssl x509 -req -in "$CLIENT_CSR" \
    -CA "$CA_CERT" -CAkey "$CA_KEY" -CAserial "$CA_SRL" \
    -out "$CLIENT_CERT" -days "$DAYS" -sha256 \
    -extfile "$EXT_FILE" 2>/dev/null
else
  openssl x509 -req -in "$CLIENT_CSR" \
    -CA "$CA_CERT" -CAkey "$CA_KEY" -CAcreateserial -CAserial "$CA_SRL" \
    -out "$CLIENT_CERT" -days "$DAYS" -sha256 \
    -extfile "$EXT_FILE" 2>/dev/null
fi
chmod u=rw,g=r,o=r "$CA_SRL"

rm --force "$CLIENT_CSR" "$EXT_FILE"

# Verify chain before packaging
openssl verify -CAfile "$CA_CERT" "$CLIENT_CERT" >/dev/null

# Copy ca.crt into staging dir and package all three files into a tar.gz archive
cp "$CA_CERT" "$STAGE_DIR/ca.crt"
chmod u=rw,g=r,o=r "$CLIENT_CERT" "$STAGE_DIR/ca.crt"

tar --create --gzip --file="$ARCHIVE_PATH" --directory="$STAGE_DIR" \
  "${CLIENT_NAME}_certificate.pem" \
  "${CLIENT_NAME}_key.pem" \
  "ca.crt"
chmod u=rw,g=,o= "$ARCHIVE_PATH"

if [ "$KEEP_FILES" -eq 1 ]; then
  cp "$CLIENT_CERT" "$OUT_DIR/"
  cp "$CLIENT_KEY" "$OUT_DIR/"
  chmod u=rw,g=r,o=r "$OUT_DIR/${CLIENT_NAME}_certificate.pem"
  chmod u=rw,g=,o= "$OUT_DIR/${CLIENT_NAME}_key.pem"
fi

echo "Generated client certificate bundle for '$CLIENT_NAME' (Subject: $CLIENT_SUBJECT, SANs: $CLIENT_SANS):"
echo "  Archive  : $ARCHIVE_PATH"
echo "  Contents : ${CLIENT_NAME}_certificate.pem, ${CLIENT_NAME}_key.pem, ca.crt"
