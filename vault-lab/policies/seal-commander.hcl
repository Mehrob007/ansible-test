# Политика для сервиса управления пломбами (Transit API без экспорта ключа)
# Политика для отправителя команд пломбам (задачи 1.39, 3.15, 3.19)
# Имеет право шифровать/расшифровывать пароли пломб и генерировать Data Keys
# через Transit Engine, но НЕ может прочитать или экспортировать сам мастер-ключ!

path "secret/data/ayon/infra/*" {
  capabilities = ["read"]
}

path "transit/encrypt/seal-master" {
  capabilities = ["update"]
}

path "transit/decrypt/seal-master" {
  capabilities = ["update"]
}

path "transit/datakey/plaintext/seal-master" {
  capabilities = ["update"]
}

