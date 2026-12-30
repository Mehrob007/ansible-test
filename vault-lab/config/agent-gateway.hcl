pid_file = "/tmp/vault-agent.pid"

vault {
  address = "https://vault:8200"
  ca_cert = "/vault/tls/ca.crt"
}

auto_auth {
  method "approle" {
    config = {
      role_id_file_path                   = "/approle/role_id"
      secret_id_file_path                 = "/approle/secret_id"
      remove_secret_id_file_after_reading = false
    }
  }

  sink "file" {
    config = {
      path = "/tmp/agent-token"
      mode = 0600
    }
  }
}

# Шаблон рендеринга секретов из KV-v2 в tmpfs (/secrets/gateway.env)
template {
  destination = "/secrets/gateway.env"
  perms       = "0440"
  contents    = <<EOH
{{- with secret "secret/data/ayon/infra/database" }}
POSTGRES_USER="{{ .Data.data.username }}"
POSTGRES_PASSWORD="{{ .Data.data.password }}"
{{- end }}
{{- with secret "secret/data/ayon/infra/redis" }}
REDIS_PASSWORD="{{ .Data.data.password }}"
{{- end }}
EOH
}
