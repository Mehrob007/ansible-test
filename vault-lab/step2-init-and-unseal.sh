#!/usr/bin/env bash
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INIT_FILE="$DIR/.runtime/init-keys.json"

echo "==> Проверка статуса контейнера ayon-vault..."
STATUS_JSON="$(docker exec ayon-vault vault status -format=json 2>/dev/null || true)"
INITIALIZED="$(echo "$STATUS_JSON" | jq -r '.initialized')"
SEALED="$(echo "$STATUS_JSON" | jq -r '.sealed')"

if [[ "$INITIALIZED" == "false" ]]; then
  echo "==> Первый запуск! Выполняем vault operator init (5 ключей Шамира, порог 3 из 5)..."
  mkdir -p "$DIR/.runtime"
  docker exec ayon-vault vault operator init -key-shares=5 -key-threshold=3 -format=json > "$INIT_FILE"
  chmod 600 "$INIT_FILE"
  echo "    [ВАЖНО] В учебных целях ключи сохранены в $INIT_FILE."
  echo "    В боевом Production эти 5 ключей раздаются разным сотрудникам и удаляются с сервера!"
  SEALED="true"
fi

if [[ "$SEALED" == "true" ]]; then
  echo "==> Хранилище запечатано (Sealed: true). Распечатываем 3 ключами из 5..."
  for idx in 0 1 2; do
    KEY="$(jq -r ".unseal_keys_b64[$idx]" "$INIT_FILE")"
    echo "    -> Вводим ключ #$((idx + 1))..."
    docker exec ayon-vault vault operator unseal "$KEY" >/dev/null
  done
  echo "==> Vault успешно распечатан (Sealed: false)!"
else 
  echo "==> Vault уже распечатан (Sealed: false)."
fi

echo "==> Ожидание выбора лидера Raft..."
sleep 2 

ROOT_TOKEN="$(jq -r '.root_token' "$INIT_FILE")"

echo "==> Включение обязательного Audit Log (/vault/logs/audit.log)..."
docker exec -e VAULT_TOKEN="$ROOT_TOKEN" ayon-vault sh -c \
  'vault audit list | grep -q "^file/" || vault audit enable file file_path=/vault/logs/audit.log'

echo ""
echo "=========================================================="
echo " HashiCorp Vault готов и распечатан!"
echo " Веб-панель (UI): https://localhost:8200"
echo " Временный Root Token для просмотра UI: $ROOT_TOKEN"
echo "=========================================================="

