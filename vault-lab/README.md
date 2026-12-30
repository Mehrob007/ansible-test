# Боевой стенд HashiCorp Vault в Docker Compose (под проект AYON Telematics)

Стенд запускает **оригинальный HashiCorp Vault** в полноценном **Production-режиме** (не `-dev`):
- Хранилище **Raft** (`/vault/file`),
- Обязательный **End-to-End TLS 1.2+** (`https://localhost:8200`),
- Блокировка памяти от сброса в swap (`IPC_LOCK` + `disable_mlock = false`) и запрет `core dumps`,
- Распечатывание хранилища **3 из 5 ключей Шамира**,
- Непрерывный **Audit Log** (`/vault/logs/audit.log`),
- Два движка секретов: **`kv-v2`** (БД, Redis, S3 — задача `С.3`) и **`transit`** (неэкспортируемый мастер-ключ пломб — задача `1.39`),
- Разделение прав (`HCL Policies`) и машинная авторизация **`AppRole`** + **`Vault Agent`** с записью секретов в RAM (`tmpfs`).

## Запуск за 4 шага

```bash
cd ~/dev/ansible-test/vault-lab

# 1. Сгенерировать локальный CA и TLS-сертификаты для Vault
./step1-generate-tls.sh

# 2. Запустить сервер HashiCorp Vault
docker compose up -d vault

# 3. Инициализировать и распечатать Vault (Shamir 3/5) + включить Audit Log
./step2-init-and-unseal.sh

# 4. Создать секреты AYON, мастер-ключ пломб (Transit), политики и AppRole
./step3-configure-ayon.sh

# 5. Запустить живую демонстрацию: Vault Agent + проверка 403 отказа + шифрование пломбы
./step4-test-services.sh 
```

## Полезные команды для экспериментов 

- **Открыть веб-панель Vault UI:** `https://localhost:8200` *(токен выводится на шаге 2; при первом входе примите локальный самоподписанный сертификат)*
- **Проверить, что будет при перезапуске сервера:**
  ```bash
  docker restart ayon-vault
  ./status.sh                           # увидите Sealed: true!
  ./step2-init-and-unseal.sh            # снова распечатать 3 ключами
  ```
- **Остановить и удалить стенд полностью:**
  ```bash
  docker compose --profile apps down -v
  ```

## Проверка интеграции с внешним проектом (`auto-tj`)

```bash
./run-autotj-check.sh
```
Скрипт проверяет доверие корпоративному УЦ (`NODE_EXTRA_CA_CERTS`), `rewrap` ключей данных в Transit, политику `decrypt-only`, изоляцию тенантов (`403`) и ротацию ключа со снятием Raft-снапшота.

