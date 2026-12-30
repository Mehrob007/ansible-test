# Доступ к паролям БД и Redis для device-gateway (только чтение)
# Политика для сервиса шлюза пломб (device-gateway)
# Разрешено читать ТОЛЬКО учётные данные БД и Redis.
# Доступ к главному ключу пломб (transit/*) закрыт по принципу Default Deny!

path "secret/data/ayon/infra/database" {
  capabilities = ["read"]
}

path "secret/data/ayon/infra/redis" {
  capabilities = ["read"]
}

