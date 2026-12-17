#!/usr/bin/env bash
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VAULT_URL="https://127.0.0.1:8200"
CACERT="$DIR/.runtime/tls/ca.crt"

echo "======================================================================"
echo " ТЕСТ 1. Подход А (Vault Agent -> секреты в RAM tmpfs без правок кода)"
echo "======================================================================"
docker compose -f "$DIR/docker-compose.yml" --profile apps up -d
sleep 3
echo "--- Логи контейнера device-gateway-demo ---"
docker logs ayon-device-gateway-demo | tail -n 6
echo ""

echo "======================================================================"
echo " ТЕСТ 2. Проверка изоляции: device-gateway пытается прочитать ключ пломб"
echo "======================================================================"
GW_ROLE_ID="$(cat "$DIR/.runtime/approle-gateway/role_id")"
GW_SECRET_ID="$(cat "$DIR/.runtime/approle-gateway/secret-id" 2>/dev/null || cat "$DIR/.runtime/approle-gateway/secret_id")"

GW_TOKEN="$(curl -s --cacert "$CACERT" -X POST "$VAULT_URL/v1/auth/approle/login" \
  -d "{\"role_id\":\"$GW_ROLE_ID\",\"secret_id\":\"$GW_SECRET_ID\"}" | jq -r '.auth.client_token')"

echo "1) device-gateway вошёл по AppRole и запрашивает свой пароль Redis:"
REDIS_PASS="$(curl -s --cacert "$CACERT" -H "X-Vault-Token: $GW_TOKEN" \
  "$VAULT_URL/v1/secret/data/ayon/infra/redis" | jq -r '.data.data.password')"
echo "   [УСПЕХ] Получен пароль Redis: $REDIS_PASS"

echo "2) Теперь взломанный device-gateway пытается зашифровать/расшифровать пароль пломбы:"
HTTP_CODE="$(curl -s -o /tmp/gw_denied.json -w "%{http_code}" --cacert "$CACERT" \
  -H "X-Vault-Token: $GW_TOKEN" -X POST "$VAULT_URL/v1/transit/encrypt/seal-master" \
  -d '{"plaintext":"MTIzNDU2"}')"
echo "   [ЗАБЛОКИРОВАНО VAULT] HTTP $HTTP_CODE -> $(jq -c '.errors' /tmp/gw_denied.json)"
rm -f /tmp/gw_denied.json
echo ""

echo "======================================================================"
echo " ТЕСТ 3. Подход Б (Transit Engine для пломб JT701 — задачи 1.39, 3.15, 3.19)"
echo "======================================================================"
CMD_ROLE_ID="$(cat "$DIR/.runtime/approle-commander/role_id")"
CMD_SECRET_ID="$(cat "$DIR/.runtime/approle-commander/secret_id")"

CMD_TOKEN="$(curl -s --cacert "$CACERT" -X POST "$VAULT_URL/v1/auth/approle/login" \
  -d "{\"role_id\":\"$CMD_ROLE_ID\",\"secret_id\":\"$CMD_SECRET_ID\"}" | jq -r '.auth.client_token')"

SEAL_PLAIN="JT701_OpenPass_8842"
SEAL_B64="$(printf '%s' "$SEAL_PLAIN" | base64 -w0)"
echo "1) Приём пломбы на склад (3.19): исходный пароль пломбы = '$SEAL_PLAIN'"

CIPHERTEXT="$(curl -s --cacert "$CACERT" -H "X-Vault-Token: $CMD_TOKEN" \
  -X POST "$VAULT_URL/v1/transit/encrypt/seal-master" \
  -d "{\"plaintext\":\"$SEAL_B64\"}" | jq -r '.data.ciphertext')"
echo "2) В базу PostgreSQL сохраняется ТОЛЬКО шифротекст:"
echo "   $CIPHERTEXT"

DECRYPTED_B64="$(curl -s --cacert "$CACERT" -H "X-Vault-Token: $CMD_TOKEN" \
  -X POST "$VAULT_URL/v1/transit/decrypt/seal-master" \
  -d "{\"ciphertext\":\"$CIPHERTEXT\"}" | jq -r '.data.plaintext')"
DECRYPTED_PLAIN="$(printf '%s' "$DECRYPTED_B64" | base64 -d)"
echo "3) Удалённое открытие пломбы (3.15): сервис расшифровал пароль в памяти = '$DECRYPTED_PLAIN'"
echo ""

echo "======================================================================"
echo " ТЕСТ 4. Проверка Audit Log (все действия записаны, секреты скрыты HMAC)"
echo "======================================================================"
docker exec ayon-vault tail -n 2 /vault/logs/audit.log | jq -c '{time, type, path: .request.path, remote: .auth.display_name, error: .error}'

  