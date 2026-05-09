#!/usr/bin/env bash
set -euo pipefail

# ==========================================================
# Move /home to a selected new disk for CloudPanel
#
# WARNING:
#   This script formats the selected disk and erases it.
#
# Usage:
#   sudo ./move-home-to-new-disk.sh
# ==========================================================

MOUNTPOINT="/home"
BACKUP_DIR="/root/home_backup_before_disk_move"
FSTAB="/etc/fstab"

log() {
  echo -e "\033[1;36m[INFO]\033[0m $*"
}

ok() {
  echo -e "\033[1;32m[ OK ]\033[0m $*"
}

warn() {
  echo -e "\033[1;33m[WARN]\033[0m $*"
}

fail() {
  echo -e "\033[1;31m[FAIL]\033[0m $*" >&2
  exit 1
}

confirm_yes() {
  local prompt="$1"
  local answer

  echo
  read -r -p "$prompt Type YES to continue: " answer
  echo

  if [[ "$answer" != "YES" ]]; then
    fail "Cancelled by user."
  fi
}

require_root() {
  if [[ "${EUID}" -ne 0 ]]; then
    fail "Run this script as root or with sudo."
  fi
}

show_disk_overview() {
  echo
  log "Current disk overview:"
  lsblk -o NAME,SIZE,FSTYPE,TYPE,MOUNTPOINTS,UUID,MODEL
  echo
}

select_disk() {
  local disks=()
  local disk
  local choice

  mapfile -t disks < <(
    lsblk -dn -o NAME,TYPE | awk '$2 == "disk" {print "/dev/" $1}'
  )

  if [[ "${#disks[@]}" -eq 0 ]]; then
    fail "No disks found."
  fi

  echo
  echo "Available disks:"
  echo "================"

  local i=1
  for disk in "${disks[@]}"; do
    local size model fstype mountpoints uuid
    size="$(lsblk -dn -o SIZE "$disk" | awk '{$1=$1; print}')"
    model="$(lsblk -dn -o MODEL "$disk" | sed 's/[[:space:]]*$//')"
    fstype="$(lsblk -dn -o FSTYPE "$disk" | awk '{$1=$1; print}')"
    mountpoints="$(lsblk -n -o MOUNTPOINTS "$disk" | tr '\n' ' ' | sed 's/[[:space:]]*$//')"
    uuid="$(blkid -s UUID -o value "$disk" 2>/dev/null || true)"

    [[ -z "$model" ]] && model="-"
    [[ -z "$fstype" ]] && fstype="-"
    [[ -z "$mountpoints" ]] && mountpoints="-"
    [[ -z "$uuid" ]] && uuid="-"

    printf "%2d) %-12s Size: %-8s Type: %-6s Mounts: %-20s Model: %s\n" \
      "$i" "$disk" "$size" "$fstype" "$mountpoints" "$model"

    i=$((i + 1))
  done

  echo
  read -r -p "Select the disk number to FORMAT and use for /home: " choice

  if ! [[ "$choice" =~ ^[0-9]+$ ]]; then
    fail "Invalid selection."
  fi

  if (( choice < 1 || choice > ${#disks[@]} )); then
    fail "Selection out of range."
  fi

  SELECTED_DISK="${disks[$((choice - 1))]}"
}

check_selected_disk() {
  local disk="$1"

  ROOT_SOURCE="$(findmnt -n -o SOURCE / || true)"
  HOME_SOURCE="$(findmnt -n -o SOURCE /home || true)"

  log "Selected disk: $disk"
  log "Root filesystem source: ${ROOT_SOURCE:-unknown}"
  log "Current /home source: ${HOME_SOURCE:-not separately mounted}"

  if [[ "$disk" == "$ROOT_SOURCE" ]]; then
    fail "$disk appears to be your root filesystem. Refusing."
  fi

  if findmnt -rn "$disk" >/dev/null 2>&1; then
    fail "$disk is currently mounted. Refusing to format it."
  fi

  if lsblk -n -o MOUNTPOINTS "$disk" | grep -q '/'; then
    fail "$disk or one of its children appears to be mounted. Refusing."
  fi

  if lsblk -n -o TYPE "$disk" | grep -q '^part$'; then
    warn "$disk has partitions."
  fi

  echo
  warn "This will ERASE all data on: $disk"
  warn "The selected disk will be formatted as ext4."
  warn "The current /home data will be copied to the new disk."
  confirm_yes "Are you absolutely sure?"
}

backup_home() {
  log "Creating backup of existing /home at: $BACKUP_DIR"
  mkdir -p "$BACKUP_DIR"

  if [[ ! -d "$MOUNTPOINT" ]]; then
    fail "$MOUNTPOINT does not exist."
  fi

  rsync -aHAX --numeric-ids "$MOUNTPOINT"/ "$BACKUP_DIR"/
  ok "Backup completed."
}

format_disk() {
  local disk="$1"

  log "Formatting $disk as ext4..."
  mkfs.ext4 -F "$disk"
  ok "Format completed."
}

copy_home_to_new_disk() {
  local disk="$1"

  log "Temporarily mounting $disk to /mnt/new-home..."
  mkdir -p /mnt/new-home
  mount "$disk" /mnt/new-home

  log "Copying existing /home data to new disk..."
  rsync -aHAX --numeric-ids "$BACKUP_DIR"/ /mnt/new-home/

  ok "Data copied."

  log "Unmounting temporary mount..."
  umount /mnt/new-home
}

update_fstab() {
  local disk="$1"
  local uuid
  local backup_file

  uuid="$(blkid -s UUID -o value "$disk")"

  if [[ -z "$uuid" ]]; then
    fail "Could not read UUID from $disk."
  fi

  ok "New disk UUID: $uuid"

  backup_file="${FSTAB}.bak.$(date +%Y%m%d-%H%M%S)"
  log "Backing up $FSTAB to $backup_file"
  cp "$FSTAB" "$backup_file"

  log "Removing old /home mount lines from $FSTAB..."
  sed -i '/[[:space:]]\/home[[:space:]]/d' "$FSTAB"

  log "Adding new UUID-based /home mount line..."

  cat >> "$FSTAB" <<EOF
UUID=$uuid /home ext4 defaults,x-systemd.device-timeout=180s 0 2
EOF

  ok "fstab updated."

  echo
  log "New /home fstab line:"
  grep '[[:space:]]/home[[:space:]]' "$FSTAB" || true
}

mount_and_verify() {
  log "Reloading systemd..."
  systemctl daemon-reload || true

  log "Testing fstab with mount -a..."
  mount -a

  log "Checking /home mount..."
  findmnt /home || fail "/home is not mounted."

  CURRENT_HOME_SOURCE="$(findmnt -n -o SOURCE /home)"
  ok "/home is mounted from: $CURRENT_HOME_SOURCE"
}

fix_cloudpanel_permissions() {
  log "Fixing CloudPanel ownership if folders exist..."

  if [[ -d /home/clp ]]; then
    if id clp >/dev/null 2>&1; then
      chown -R clp:clp /home/clp/
      ok "Fixed ownership for /home/clp"
    else
      warn "User/group clp does not exist. Skipped /home/clp ownership fix."
    fi
  else
    warn "/home/clp does not exist. Skipped."
  fi

  if [[ -d /home/mysql ]]; then
    if id mysql >/dev/null 2>&1; then
      chown -R mysql:mysql /home/mysql/
      ok "Fixed ownership for /home/mysql"
    else
      warn "User/group mysql does not exist. Skipped /home/mysql ownership fix."
    fi
  else
    warn "/home/mysql does not exist. Skipped."
  fi
}

main() {
  require_root

  show_disk_overview
  select_disk

  echo
  log "You selected: $SELECTED_DISK"
  show_disk_overview

  check_selected_disk "$SELECTED_DISK"
  backup_home
  format_disk "$SELECTED_DISK"
  copy_home_to_new_disk "$SELECTED_DISK"
  update_fstab "$SELECTED_DISK"
  mount_and_verify
  fix_cloudpanel_permissions

  echo
  log "Final disk overview:"
  lsblk -o NAME,SIZE,FSTYPE,TYPE,MOUNTPOINTS,UUID,MODEL

  echo
  ok "Done."
  echo
  echo "Backup of old /home:"
  echo "  $BACKUP_DIR"
  echo
  echo "Recommended next step:"
  echo "  reboot"
  echo
  echo "After reboot, verify:"
  echo "  findmnt /home"
  echo "  df -h /home"
  echo "  ls -lah /home"
}

main "$@"