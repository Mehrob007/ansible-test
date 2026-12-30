#!/usr/bin/env bash
set -euo pipefail

LAB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STATE_DIR="$LAB_DIR/.lab"
CACHE_DIR="$STATE_DIR/cache"
SSH_DIR="$STATE_DIR/ssh"
VMS_DIR="$STATE_DIR/vms"
SEEDS_DIR="$STATE_DIR/seeds"

OVA_URL="https://cloud-images.ubuntu.com/noble/current/noble-server-cloudimg-amd64.ova"
OVA_FILE="$CACHE_DIR/ubuntu-24.04-cloudimg.ova"
BASE_VDI="$CACHE_DIR/ubuntu-24.04-base.vdi"
SSH_KEY="$SSH_DIR/id_ed25519"

# Описание ВМ: ИМЯ | SSH_PORT | MAC_NAT | MAC_LAN | LAN_IP | EXTRA_PF
VMS=(
  "ansible-web1|2221|080027AA0101|080027AA0201|10.10.10.11|http,tcp,127.0.0.1,8080,,80"
  "ansible-db1|2222|080027AA0102|080027AA0202|10.10.10.12|"
)

format_mac_colon() {
  local m
  m="$(echo "$1" | tr '[:upper:]' '[:lower:]')"
  echo "${m:0:2}:${m:2:2}:${m:4:2}:${m:6:2}:${m:8:2}:${m:10:2}"
}

check_prereqs() {
  for cmd in VBoxManage curl bsdtar ssh-keygen ssh; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
      echo "[ОШИБКА] Не найдена утилита '$cmd'." >&2
      exit 1
    fi
  done

  if ! VBoxManage list vms >/dev/null 2>&1; then
    echo "[ОШИБКА] VirtualBox не смог обратиться к ядерному модулю vboxdrv." >&2
    echo "         Если вы только что обновили ядро через pacman -Syu — сначала выполните reboot!" >&2
    exit 1
  fi
}

prepare_ssh_key() {
  mkdir -p "$SSH_DIR"
  chmod 700 "$SSH_DIR"
  if [[ ! -f "$SSH_KEY" ]]; then
    echo "==> Генерация SSH-ключа для стенда ($SSH_KEY)..."
    ssh-keygen -t ed25519 -f "$SSH_KEY" -N "" -C "devops@ansible-lab" >/dev/null
  fi
}

prepare_base_image() {
  mkdir -p "$CACHE_DIR"
  if [[ ! -f "$BASE_VDI" ]]; then
    if [[ ! -f "$OVA_FILE" ]]; then
      echo "==> Скачивание официального образа Ubuntu 24.04 LTS Cloud Image (~650 МБ)..."
      curl -fL --continue-at - -o "$OVA_FILE.part" "$OVA_URL"
      mv "$OVA_FILE.part" "$OVA_FILE"
    fi

    echo "==> Распаковка и подготовка базового диска VDI..."
    local tmp_extract="$CACHE_DIR/extract_tmp"
    rm -rf "$tmp_extract"
    mkdir -p "$tmp_extract"
    bsdtar -xf "$OVA_FILE" -C "$tmp_extract" '*.vmdk'
    local vmdk_file
    vmdk_file="$(find "$tmp_extract" -name '*.vmdk' | head -n 1)"

    VBoxManage clonemedium disk "$vmdk_file" "$BASE_VDI" --format VDI
    VBoxManage modifymedium disk "$BASE_VDI" --resize 10240
    # Закрываем регистрацию базового диска в медиа-реестре, чтобы чисто клонировать от файла
    VBoxManage closemedium disk "$BASE_VDI" >/dev/null 2>&1 || true
    rm -rf "$tmp_extract"
  fi
}

build_seed_iso() {
  local vm_name="$1"
  local hostname="${vm_name#ansible-}"
  local mac_nat_colon="$2"
  local mac_lan_colon="$3"
  local lan_ip="$4"
  local pubkey
  pubkey="$(cat "${SSH_KEY}.pub")"

  local work="$SEEDS_DIR/$vm_name"
  local iso_path="$SEEDS_DIR/${vm_name}-cidata.iso"
  rm -rf "$work" "$iso_path"
  mkdir -p "$work"

  cat > "$work/meta-data" <<EOF
instance-id: ${vm_name}-01
local-hostname: ${hostname}
EOF

  cat > "$work/user-data" <<EOF
#cloud-config
users:
  - name: devops
    groups: [sudo, adm]
    shell: /bin/bash
    sudo: ALL=(ALL) NOPASSWD:ALL
    lock_passwd: false 
    plain_text_passwd: devops
    ssh_authorized_keys:
      - ${pubkey}

ssh_pwauth: true
package_update: false
EOF

  cat > "$work/network-config" <<EOF
version: 2
ethernets:
  nat0:
    match:
      macaddress: "${mac_nat_colon}"
    set-name: eth0
    dhcp4: true
  lan0:
    match:
      macaddress: "${mac_lan_colon}"
    set-name: eth1
    addresses:
      - ${lan_ip}/24
EOF

  bsdtar -cf "$iso_path" --format iso9660 --options "iso9660:volume-id=CIDATA" \
    -C "$work" meta-data user-data network-config
  rm -rf "$work"
}

create_and_start_vm() {
  local spec="$1"
  IFS='|' read -r vm_name ssh_port mac_nat mac_lan lan_ip extra_pf <<< "$spec"

  if VBoxManage showvminfo "$vm_name" >/dev/null 2>&1; then
    local state
    state="$(VBoxManage showvminfo "$vm_name" --machinereadable | awk -F'=' '/^VMState=/{gsub(/"/,"",$2); print $2}')"
    if [[ "$state" == "running" ]]; then
      echo "==> ВМ $vm_name уже запущена (SSH порт $ssh_port)."
      return 0
    fi
    echo "==> Запуск существующей ВМ $vm_name..."
    VBoxManage startvm "$vm_name" --type headless
    return 0
  fi

  echo "==> Создание ВМ $vm_name (RAM: 1024MB, SSH: 127.0.0.1:$ssh_port, LAN: $lan_ip)..."
  mkdir -p "$VMS_DIR" "$SEEDS_DIR"

  local mac_nat_colon mac_lan_colon
  mac_nat_colon="$(format_mac_colon "$mac_nat")"
  mac_lan_colon="$(format_mac_colon "$mac_lan")"
  build_seed_iso "$vm_name" "$mac_nat_colon" "$mac_lan_colon" "$lan_ip"

  VBoxManage createvm --name "$vm_name" --ostype "Ubuntu_64" --register --basefolder "$VMS_DIR" >/dev/null

  VBoxManage modifyvm "$vm_name" \
    --cpus=1 \
    --memory=1024 \
    --vram=16 \
    --graphicscontroller=vmsvga \
    --firmware=bios \
    --rtc-use-utc=on \
    --boot1=disk --boot2=dvd --boot3=none --boot4=none \
    --nic1=nat --nic-type1=82540EM --mac-address1="$mac_nat" \
    --nat-pf1="ssh,tcp,127.0.0.1,${ssh_port},,22" \
    --nic2=intnet --intnet2="ansible-lab" --nic-type2=82540EM --mac-address2="$mac_lan"

  if [[ -n "$extra_pf" ]]; then
    VBoxManage modifyvm "$vm_name" --nat-pf1="$extra_pf"
  fi

  local vm_disk="$VMS_DIR/$vm_name/${vm_name}.vdi"
  local seed_iso="$SEEDS_DIR/${vm_name}-cidata.iso"

  VBoxManage clonemedium disk "$BASE_VDI" "$vm_disk" --format VDI >/dev/null
  VBoxManage storagectl "$vm_name" --name="SATA" --add=sata --controller=IntelAhci --portcount=2 --bootable=on
  VBoxManage storageattach "$vm_name" --storagectl="SATA" --port=0 --device=0 --type=hdd --medium="$vm_disk"
  VBoxManage storageattach "$vm_name" --storagectl="SATA" --port=1 --device=0 --type=dvddrive --medium="$seed_iso"

  echo "==> Запуск $vm_name в фоновом режиме (headless)..."
  VBoxManage startvm "$vm_name" --type headless 
}

wait_for_ssh() {
  local spec="$1"
  IFS='|' read -r vm_name ssh_port _ <<< "$spec"
  echo -n "==> Ожидание готовности SSH и cloud-init на $vm_name (127.0.0.1:$ssh_port)"
  for _ in {1..60}; do
    if ssh -i "$SSH_KEY" \
         -o StrictHostKeyChecking=no \
         -o UserKnownHostsFile=/dev/null \
         -o ConnectTimeout=2 \
         -o BatchMode=yes \
         -p "$ssh_port" devops@127.0.0.1 "cloud-init status --wait >/dev/null 2>&1 || true" >/dev/null 2>&1; then
      echo " [OK]"
      return 0
    fi
    echo -n "."
    sleep 3
  done
  echo " [TIMEOUT]"
  echo "[ПРЕДУПРЕЖДЕНИЕ] ВМ $vm_name ещё загружается. Подождите 15-20 секунд и проверьте: ./lab.sh status"
}

cmd_up() {
  check_prereqs
  prepare_ssh_key
  prepare_base_image
  for spec in "${VMS[@]}"; do
    create_and_start_vm "$spec"
  done
  for spec in "${VMS[@]}"; do
    wait_for_ssh "$spec"
  done
  echo ""
  echo "=========================================================="
  echo " Стенд готов! 2 полноценные ВМ запущены в VirtualBox:"
  echo "   - web1 : SSH 127.0.0.1:2221 | LAN 10.10.10.11 | HTTP http://localhost:8080"
  echo "   - db1  : SSH 127.0.0.1:2222 | LAN 10.10.10.12"
  echo ""
  echo " Проверьте связь через Ansible:"
  echo "   ansible all -m ping"
  echo ""
  echo " Запустите ваш первый боевой плейбук:"
  echo "   ansible-playbook playbook.yml"
  echo "=========================================================="
}

cmd_down() {
  check_prereqs
  for spec in "${VMS[@]}"; do
    IFS='|' read -r vm_name _ <<< "$spec"
    if VBoxManage showvminfo "$vm_name" >/dev/null 2>&1; then
      echo "==> Остановка и удаление ВМ $vm_name..."
      VBoxManage controlvm "$vm_name" poweroff >/dev/null 2>&1 || true
      sleep 1
      VBoxManage unregistervm "$vm_name" --delete >/dev/null 2>&1 || true
    fi
    local seed_iso="$SEEDS_DIR/${vm_name}-cidata.iso"
    if [[ -f "$seed_iso" ]]; then
      VBoxManage closemedium dvd "$seed_iso" --delete >/dev/null 2>&1 || rm -f "$seed_iso"
    fi
  done
  echo "==> Все тестовые ВМ удалены (скачанный базовый образ в .lab/cache сохранён для быстрого пересоздания)."
}

cmd_status() {
  check_prereqs
  for spec in "${VMS[@]}"; do
    IFS='|' read -r vm_name ssh_port _ _ lan_ip _ <<< "$spec"
    if VBoxManage showvminfo "$vm_name" >/dev/null 2>&1; then
      local state
      state="$(VBoxManage showvminfo "$vm_name" --machinereadable | awk -F'=' '/^VMState=/{gsub(/"/,"",$2); print $2}')"
      echo "$vm_name : state=$state | ssh=127.0.0.1:$ssh_port | lan=$lan_ip"
    else
      echo "$vm_name : не создана"
    fi
  done
}

cmd_ssh() {
  local target="${1:-web1}"
  local port=""
  case "$target" in
    web1|ansible-web1) port=2221 ;;
    db1|ansible-db1)   port=2222 ;;
    *) echo "Использование: ./lab.sh ssh [web1|db1]" >&2; exit 1 ;;
  esac
  exec ssh -i "$SSH_KEY" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -p "$port" devops@127.0.0.1
}

case "${1:-help}" in
  up)     cmd_up ;;
  down)   cmd_down ;;
  status) cmd_status ;;
  ping)   ansible all -i "$LAB_DIR/inventory.ini" -m ping ;;
  check)  ansible-playbook -i "$LAB_DIR/inventory.ini" "$LAB_DIR/playbook.yml" --check --diff ;;
  ssh)    shift; cmd_ssh "${1:-web1}" ;;
  lint)
    ansible-playbook --syntax-check "$LAB_DIR/playbook.yml"
    ansible-lint "$LAB_DIR/playbook.yml"
    ;;
  *)
    echo "Управление локальным Ansible-стендом (VirtualBox + Ubuntu 24.04):"
    echo "  ./lab.sh up          — скачать образ, создать и запустить 2 ВМ (web1, db1)"
    echo "  ./lab.sh status      — показать статус ВМ"
    echo "  ./lab.sh ssh web1    — зайти по SSH внутрь ВМ (web1 или db1)"
    echo "  ./lab.sh lint        — проверить синтаксис и линтер playbook.yml"
    echo "  ./lab.sh down        — полностью остановить и удалить тестовые ВМ"
    ;;
esac

