#!/usr/bin/env bash
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INIT_FILE="$DIR/.runtime/init-keys.json"
CACERT="$DIR/.runtime/tls/ca.crt"
VAULT_URL="https://127.0.0.1:8200"

# 1. Убедимся, что наш контейнер KMS запущен и распечатан
"$DIR/step2-init-and-unseal.sh" >/dev/null

ROOT_TOKEN="$(jq -r '.root_token' "$INIT_FILE")"
vault_cmd() {
  docker exec -i -e VAULT_TOKEN="$ROOT_TOKEN" ayon-vault vault "$@"
}

echo "==> Настройка тенанта 'autotj' в KMS согласно ТЗ v1.2..."
# Рабочий ключ auto-tj (aes256-gcm96, exportable=false, derived=false — под AEAD associated_data)
vault_cmd write -f transit/keys/autotj-field-kek type=aes256-gcm96 exportable=false derived=false >/dev/null

# Тестовый ключ с derived=true — чтобы наглядно показать ошибку с associated_data без context
vault_cmd write -f transit/keys/autotj-derived-wrong type=aes256-gcm96 exportable=false derived=true >/dev/null

# Политика runtime (для подов web и notification-dispatcher: ТОЛЬКО decrypt!)
vault_cmd policy write autotj-runtime - <<'EOF' >/dev/null
path "transit/decrypt/autotj-field-kek" {
  capabilities = ["update"]
}
EOF

# Политика оператора миграции/ротации ключей (для джобы importer keys:init/rotate/rewrap)
vault_cmd policy write autotj-operator - <<'EOF' >/dev/null
path "transit/encrypt/autotj-field-kek" { 
  capabilities = ["update"] 
}
path "transit/decrypt/autotj-field-kek" {
  capabilities = ["update"]
}
path "transit/encrypt/autotj-derived-wrong" {
  capabilities = ["update"]
}
EOF

RUNTIME_TOKEN="$(vault_cmd token create -policy="autotj-runtime" -ttl=1h -field=token)"
OPERATOR_TOKEN="$(vault_cmd token create -policy="autotj-operator" -ttl=1h -field=token)"

echo ""
echo "--- ПРОВЕРКА 0: Запуск Node.js БЕЗ доверия внутреннему УЦ KMS (п. 2.1.6 ТЗ) ---"
if node -e "fetch('$VAULT_URL/v1/sys/health').then(()=>process.exit(0)).catch((e)=>{console.log('✅ [ОЖИДАЕМЫЙ ОТКАЗ TLS без NODE_EXTRA_CA_CERTS]:', e.cause?.code || e.message); process.exit(0)})"; then
  true
fi

echo ""
echo "--- ПРОВЕРКИ 1–8: Прогон боевого модуля @secret-sdk/field-crypto из /home/sk/dev/auto-tj ---"
NODE_EXTRA_CA_CERTS="$CACERT" \
TEST_VAULT_ADDR="$VAULT_URL" \
TEST_RUNTIME_TOKEN="$RUNTIME_TOKEN" \
TEST_OPERATOR_TOKEN="$OPERATOR_TOKEN" \
node "$DIR/verify-autotj-kms.mjs"

echo ""
echo "--- ПРОВЕРКА 9: Ротация ключа в KMS (v1 -> v2) + внеочередной снапшот Raft (п. 3.2.6 ТЗ) ---"
vault_cmd write -f transit/keys/autotj-field-kek/rotate >/dev/null
mkdir -p "$DIR/.runtime/snapshots"
SNAP_FILE="$DIR/.runtime/snapshots/kms-after-autotj-rotate.snap"
docker exec -e VAULT_TOKEN="$ROOT_TOKEN" ayon-vault vault operator raft snapshot save /tmp/autotj.snap
docker cp ayon-vault:/tmp/autotj.snap "$SNAP_FILE"
LATEST_VER="$(vault_cmd read -format=json transit/keys/autotj-field-kek | jq -r '.data.latest_version')"
SNAP_SIZE="$(stat -c%s "$SNAP_FILE")"
echo "✅ [PASS] 9. Ключ autotj-field-kek ротирован до версии v${LATEST_VER}, внеочередной Raft-снапшот сохранён (${SNAP_SIZE} байт)!"

