# Локальный DevOps-стенд Ansible (Arch Linux + VirtualBox)

Стенд поднимает **2 полноценные виртуальные машины Ubuntu 24.04 LTS** в вашем VirtualBox без необходимости ставить Vagrant из AUR:

- **`ansible-web1`** — веб-сервер (`SSH 127.0.0.1:2221`, внутренняя сеть `10.10.10.11`, проброс HTTP на `http://localhost:8080`)
- **`ansible-db1`** — сервер БД Redis (`SSH 127.0.0.1:2222`, внутренняя сеть `10.10.10.12`)

## Быстрый старт

1. **Поднять обе ВМ одной командой:**
   ```bash
   ./lab.sh up
   ```

2. **Проверить связь через Ansible (Ad-hoc команды):**
   ```bash
   ansible all -m ping
   ansible all -a "uname -a"
   ```

3. **Проверить плейбук линтером и в режиме Dry-Run (`--check`):**
   ```bash
   ansible-lint playbook.yml
   ansible-playbook playbook.yml --check --diff
   ```

4. **Применить плейбук (настроить обе ВМ):**
   ```bash
   ansible-playbook playbook.yml
   ```
   После выполнения откройте в браузере: http://localhost:8080

5. **Полезные команды стенда:**
   ```bash
   ./lab.sh status     # статус виртуалок
   ./lab.sh ssh web1   # зайти внутрь web1 по SSH
   ./lab.sh ssh db1    # зайти внутрь db1 по SSH
   ./lab.sh down       # удалить обе ВМ после тренировки
   ```

## Частые команды и отладка

- **Запуск только веб-сервера или БД (по тегам):**
  ```bash
  ansible-playbook playbook.yml --tags nginx
  ansible-playbook playbook.yml --tags redis
  ```
- **Проверка синтаксиса и линтера:**
  ```bash
  ./lab.sh lint
  ```
- **Быстрый запуск через `Makefile`:**
  ```bash
  make up
  make ping
  make check
  make apply
  ```
- **Доверие локальному CA при запуске Node.js против `vault-lab`:**
  ```bash
  NODE_EXTRA_CA_CERTS=vault-lab/.runtime/tls/ca.crt node script.mjs
  ```