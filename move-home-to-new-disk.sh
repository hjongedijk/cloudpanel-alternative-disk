#!/usr/bin/env bash
set -euo pipefail

# ==========================================================
# CloudPanel /home disk migration script
#
# Runs interactively and lets you select a disk.
#
# Remote usage:
#   curl -fsSL https://raw.githubusercontent.com/hjongedijk/cloudpanel-alternative-disk/main/move-home-to-new-disk.sh | sudo bash
#
# Or as root:
#   bash -c "$(curl -fsSL https://raw.githubusercontent.com/hjongedijk/cloudpanel-alternative-disk/main/move-home-to-new-disk.sh)"
#
# WARNING:
#   This script formats the selected disk and erases all data on it.
# ==========================================================

MOUNTPOINT="/home"
BACKUP_DIR="/root/home_backup_before_disk_move"
FSTAB="/etc/fstab"
TEMP_MOUNT="/mnt/new-home"

SELECTED_DISK=""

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

require_root() {
  if [[ "${EUID}" -ne 0 ]]; then
    fail "Run this as root. Example: curl -fsSL URL | sudo bash"
  fi
}

require_commands() {
  local missing=()

  for cmd in lsblk findmnt blkid mkfs.ext4 mount umount rsync sed awk grep cp mkdir date df; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
      missing+=("$cmd")
    fi
  done

  if [[ "${#missing[@]}" -gt 0 ]]; then
    fail "Missing required command(s): ${missing[*]}"
  fi
}

confirm_yes() {
  local prompt="$1"
  local answer=""

  echo
  read -r -p "$prompt Type YES to continue: " answer
  echo

  if [[ "$answer" != "YES" ]]; then
    fail "Cancelled."
  fi
}

pause_enter() {
  echo
  read -r -p "Press Enter to continue..."
  echo
}

show_header() {
  clear 2>/dev/null || true
  echo "=========================================================="
  echo " CloudPanel /home Disk Migration"
  echo "=========================================================="
  echo
  echo "This script will:"
  echo "  1. Let you select a new disk"
  echo "  2. Backup current /home to $BACKUP_DIR"
  echo "  3. Format the selected disk as ext4"
  echo "  4. Copy /home data to the new disk"
  echo "  5. Mount the new disk as /home"
  echo "  6. Add a UUID-based /etc/fstab entry"
  echo
  echo "WARNING: The selected disk will be erased."
  echo
}

show_disk_overview() {
  echo
  log "Current disk overview:"
  lsblk -o NAME,SIZE,FSTYPE,TYPE,MOUNTPOINTS,UUID,MODEL
  echo
}

select_disk() {
  local disks=()
  local disk=""
  local choice=""
  local i=1

  mapfile -t disks < <(
    lsblk -dn -o NAME,TYPE | awk '$2 == "disk" {print "/dev/" $1}'
  )

  if [[ "${#disks[@]}" -eq 0 ]]; then
    fail "No disks found."
  fi

  echo
  echo "Available disks:"
  echo "================"

  for disk in "${disks[@]}"; do
    local size=""
    local model=""
    local fstype=""
    local mounts=""
    local uuid=""

    size="$(lsblk -dn -o SIZE "$disk" | awk '{$1=$1; print}')"
    model="$(lsblk -dn -o MODEL "$disk" | sed 's/[[:space:]]*$//')"
    fstype="$(lsblk -dn -o FSTYPE "$disk" | awk '{$1=$1; print}')"
    mounts="$(lsblk -n -o MOUNTPOINTS "$disk" | tr '\n' ' ' | sed 's/[[:space:]]*$//')"
    uuid="$(blkid -s UUID -o value "$disk" 2>/dev/null || true)"

    [[ -z "$model" ]] && model="-"
    [[ -z "$fstype" ]] && fstype="-"
    [[ -z "$mounts" ]] && mounts="-"
    [[ -z "$uuid" ]] && uuid="-"

    printf "%2d) %-12s Size: %-8s FSType: %-8s Mounts: %-25s Model: %s\n" \
      "$i" "$disk" "$size" "$fstype" "$mounts" "$model"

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
  local root_source=""
  local home_source=""

  root_source="$(findmnt -n -o SOURCE / || true)"
  home_source="$(findmnt -n -o SOURCE /home || true)"

  echo
  log "Selected disk: $disk"
  log "Root filesystem source: ${root_source:-unknown}"
  log "Current /home source: ${home_source:-not separately mounted}"

  if [[ "$disk" == "$root_source" ]]; then
    fail "$disk appears to be your root filesystem. Refusing."
  fi

  if [[ "$disk" == "$home_source" ]]; then
    fail "$disk is already mounted as /home. Refusing."
  fi

  if findmnt -rn "$disk" >/dev/null 2>&1; then
    fail "$disk is currently mounted. Refusing to format it."
  fi

  if lsblk -n -o MOUNTPOINTS "$disk" | grep -q '/'; then
    fail "$disk or one of its child devices appears to be mounted. Refusing."
  fi

  if lsblk -n -o TYPE "$disk" | grep -q '^part$'; then
    warn "$disk has partitions."
  fi

  echo
  warn "You selected: $disk"
  warn "ALL DATA on $disk will be erased."
  warn "Current /home will be backed up to: $BACKUP_DIR"
  warn "Then $disk will become the new /home disk."

  confirm_yes "Are you absolutely sure?"
}

backup_home() {
  log "Creating backup directory: $BACKUP_DIR"
  mkdir -p "$BACKUP_DIR"

  if [[ ! -d "$MOUNTPOINT" ]]; then
    fail "$MOUNTPOINT does not exist."
  fi

  log "Copying current /home to backup..."
  rsync -aHAX --numeric-ids "$MOUNTPOINT"/ "$BACKUP_DIR"/

  ok "Backup completed: $BACKUP_DIR"
}

format_disk() {
  local disk="$1"

  log "Wiping old filesystem signatures on $disk if possible..."
  if command -v wipefs >/dev/null 2>&1; then
    wipefs -a "$disk"
  else
    warn "wipefs not found. Skipping signature wipe."
  fi

  log "Formatting $disk as ext4..."
  mkfs.ext4 -F "$disk"

  ok "Format completed."
}

copy_home_to_new_disk() {
  local disk="$1"

  log "Creating temporary mount point: $TEMP_MOUNT"
  mkdir -p "$TEMP_MOUNT"

  log "Mounting $disk to $TEMP_MOUNT..."
  mount "$disk" "$TEMP_MOUNT"

  log "Copying backed up /home data to new disk..."
  rsync -aHAX --numeric-ids "$BACKUP_DIR"/ "$TEMP_MOUNT"/

  sync

  ok "Data copied to new disk."

  log "Unmounting temporary mount..."
  umount "$TEMP_MOUNT"
}

update_fstab() {
  local disk="$1"
  local uuid=""
  local backup_file=""

  uuid="$(blkid -s UUID -o value "$disk" 2>/dev/null || true)"

  if [[ -z "$uuid" ]]; then
    fail "Could not read UUID from $disk."
  fi

  ok "New disk UUID: $uuid"

  backup_file="${FSTAB}.bak.$(date +%Y%m%d-%H%M%S)"
  log "Backing up $FSTAB to $backup_file"
  cp "$FSTAB" "$backup_file"

  log "Removing existing /home mount lines from $FSTAB..."
  sed -i '/[[:space:]]\/home[[:space:]]/d' "$FSTAB"

  log "Adding new UUID-based /home mount line..."
  cat >> "$FSTAB" <<EOF
UUID=$uuid /home ext4 defaults,x-systemd.device-timeout=180s 0 2
EOF

  ok "fstab updated."

  echo
  log "Current /home fstab line:"
  grep '[[:space:]]/home[[:space:]]' "$FSTAB" || true
}

mount_and_verify() {
  log "Reloading systemd units..."
  systemctl daemon-reload || true

  log "Testing /etc/fstab with mount -a..."
  mount -a

  log "Checking /home mount..."
  findmnt /home || fail "/home is not mounted."

  local source=""
  source="$(findmnt -n -o SOURCE /home)"
  ok "/home is mounted from: $source"

  log "Disk usage for /home:"
  df -h /home
}

fix_cloudpanel_permissions() {
  log "Fixing CloudPanel ownership if folders/users exist..."

  if [[ -d /home/clp ]]; then
    if id clp >/dev/null 2>&1; then
      chown -R clp:clp /home/clp/
      ok "Fixed ownership: /home/clp"
    else
      warn "User clp does not exist. Skipped /home/clp ownership fix."
    fi
  else
    warn "/home/clp does not exist. Skipped."
  fi

  if [[ -d /home/mysql ]]; then
    if id mysql >/dev/null 2>&1; then
      chown -R mysql:mysql /home/mysql/
      ok "Fixed ownership: /home/mysql"
    else
      warn "User mysql does not exist. Skipped /home/mysql ownership fix."
    fi
  else
    warn "/home/mysql does not exist. Skipped."
  fi
}

final_summary() {
  echo
  log "Final disk overview:"
  lsblk -o NAME,SIZE,FSTYPE,TYPE,MOUNTPOINTS,UUID,MODEL

  echo
  ok "Migration completed."
  echo
  echo "Backup of old /home:"
  echo "  $BACKUP_DIR"
  echo
  echo "Verify now:"
  echo "  findmnt /home"
  echo "  df -h /home"
  echo "  ls -lah /home"
  echo
  echo "Recommended:"
  echo "  reboot"
  echo
  echo "After reboot, verify again:"
  echo "  findmnt /home"
  echo "  df -h /home"
}

main() {
  require_root
  require_commands
  show_header
  show_disk_overview
  pause_enter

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
  final_summary
}

main "$@"
