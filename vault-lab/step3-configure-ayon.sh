#!/usr/bin/env bash
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INIT_FILE="$DIR/.runtime/init-keys.json"
ROOT_TOKEN="$(jq -r '.root_token' "$INIT_FILE")"

vault_cmd() {
  docker exec -i -e VAULT_TOKEN="$ROOT_TOKEN" ayon-vault vault "$@"
}

echo "==> 1. Подключение движков секретов: KV-v2 (secret/) и Transit (transit/)..."
vault_cmd secrets list | grep -q '^secret/'  || vault_cmd secrets enable -path=secret kv-v2
vault_cmd secrets list | grep -q '^transit/' || vault_cmd secrets enable transit

echo "==> 2. Запись инфраструктурных паролей AYON в KV-v2 (задача С.3)..."
vault_cmd kv put secret/ayon/infra/database \
  username="ayon_app" \
  password="Pg_Strong_Password_2026!" >/dev/null

vault_cmd kv put secret/ayon/infra/redis \
  password="DevOpsSecret123" >/dev/null

vault_cmd kv put secret/ayon/infra/s3 \
  access_key="ayon_s3_admin" \
  secret_key="S3_Seaweed_Secret_99!" >/dev/null

echo "==> 3. Создание НЕЭКСПОРТИРУЕМОГО главного ключа пломб в Transit (задача 1.39)..."
vault_cmd write -f transit/keys/seal-master type=aes256-gcm96 >/dev/null

echo "==> 4. Загрузка HCL-политик минимальных привилегий (Least Privilege)..."
vault_cmd policy write device-gateway - < "$DIR/policies/device-gateway.hcl" 
vault_cmd policy write seal-commander - < "$DIR/policies/seal-commander.hcl"

echo "==> 5. Включение машинной аутентификации AppRole и создание ролей сервисов..." 
vault_cmd auth list | grep -q '^approle/' || vault_cmd auth enable approle

# Роль для шлюза устройств (видит только БД и Redis, токен живёт 1 час)
vault_cmd write auth/approle/role/device-gateway \
  token_policies="device-gateway" \
  token_ttl=1h \
  token_max_ttl=4h >/dev/null

# Роль для отправителя команд пломбам (может шифровать/расшифровывать пароли пломб)
vault_cmd write auth/approle/role/seal-commander \
  token_policies="seal-commander" \
  token_ttl=1h \
  token_max_ttl=4h >/dev/null

echo "==> 6. Выпуск учётных данных AppRole (role_id + secret_id) для сервисов..."
GW_APPROLE_DIR="$DIR/.runtime/approle-gateway"
CMD_APPROLE_DIR="$DIR/.runtime/approle-commander"
mkdir -p "$GW_APPROLE_DIR" "$CMD_APPROLE_DIR"

vault_cmd read -field=role_id auth/approle/role/device-gateway/role-id > "$GW_APPROLE_DIR/role_id"
vault_cmd write -f -field=secret_id auth/approle/role/device-gateway/secret-id > "$GW_APPROLE_DIR/secret_id"
chmod 644 "$GW_APPROLE_DIR/role_id" "$GW_APPROLE_DIR/secret_id"

vault_cmd read -field=role_id auth/approle/role/seal-commander/role-id > "$CMD_APPROLE_DIR/role_id"
vault_cmd write -f -field=secret_id auth/approle/role/seal-commander/secret-id > "$CMD_APPROLE_DIR/secret_id"
chmod 600 "$CMD_APPROLE_DIR/role_id" "$CMD_APPROLE_DIR/secret_id"

echo ""
echo "==> Конфигурация AYON в HashiCorp Vault полностью применена!"

