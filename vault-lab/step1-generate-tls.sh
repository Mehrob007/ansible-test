#!/usr/bin/env bash
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TLS_DIR="$DIR/.runtime/tls"
mkdir -p "$TLS_DIR"

if [[ -f "$TLS_DIR/vault.crt" && -f "$TLS_DIR/vault.key" ]]; then
  echo "==> TLS-сертификаты уже существуют в $TLS_DIR"
  exit 0
fi

echo "==> 1. Генерация локального корневого центра сертификации (Root CA)..."
openssl genrsa -out "$TLS_DIR/ca.key" 4096 2>/dev/null
openssl req -x509 -new -nodes -key "$TLS_DIR/ca.key" -sha256 -days 3650 \
  -subj "/CN=AYON Internal Vault CA" \
  -out "$TLS_DIR/ca.crt"

echo "==> 2. Генерация TLS-сертификата для сервера Vault (SAN: vault, localhost, 127.0.0.1)..."
openssl genrsa -out "$TLS_DIR/vault.key" 2048 2>/dev/null

cat > "$TLS_DIR/openssl-san.cnf" <<EOF
[req]
distinguished_name = req_distinguished_name
req_extensions     = v3_req
prompt             = no 

[req_distinguished_name]
CN = vault

[v3_req]
basicConstraints = CA:FALSE
keyUsage         = digitalSignature, keyEncipherment
extendedKeyUsage = serverAuth
subjectAltName   = @alt_names 
 
[alt_names]
DNS.1 = vault
DNS.2 = localhost
IP.1  = 127.0.0.1
EOF

openssl req -new -key "$TLS_DIR/vault.key" \
  -config "$TLS_DIR/openssl-san.cnf" \
  -out "$TLS_DIR/vault.csr"

openssl x509 -req -in "$TLS_DIR/vault.csr" \
  -CA "$TLS_DIR/ca.crt" -CAkey "$TLS_DIR/ca.key" -CAcreateserial \
  -out "$TLS_DIR/vault.crt" -days 825 -sha256 \
  -extensions v3_req -extfile "$TLS_DIR/openssl-san.cnf" 2>/dev/null

rm -f "$TLS_DIR/vault.csr" "$TLS_DIR/openssl-san.cnf" "$TLS_DIR/ca.srl"
chmod 644 "$TLS_DIR/ca.crt" "$TLS_DIR/vault.crt" "$TLS_DIR/vault.key"
chmod 600 "$TLS_DIR/ca.key"

echo "==> TLS-сертификаты готовы ($TLS_DIR)!"

