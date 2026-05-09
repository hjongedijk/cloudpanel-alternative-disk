# CloudPanel Alternative `/home` Disk

This repository provides an interactive script to move CloudPanel’s `/home` directory to a separate disk.

It is useful when your CloudPanel VM has a small root disk, but you want website data, CloudPanel users, and MySQL-related CloudPanel data stored on a larger attached disk.

- Select a new disk from an interactive menu  
- Format the selected disk as **ext4**  
- Back up the existing `/home` directory  
- Copy existing `/home` data to the new disk  
- Mount the new disk as `/home`  
- Configure `/etc/fstab` using the disk **UUID** instead of `/dev/sdX`  
- Fix CloudPanel folder ownership for `/home/clp` and `/home/mysql`  

---

## 📑 Index

- [✅ Quick Start](#-quick-start)
- [🧰 What the script does](#-what-the-script-does)
- [⚠️ Notes & Warnings](#️-notes--warnings)
- [📋 Example Workflow](#-example-workflow)
- [💾 fstab Mount Configuration](#-fstab-mount-configuration)
- [🧪 Verify After Reboot](#-verify-after-reboot)
- [🧯 Recovery Notes](#-recovery-notes)
- [📦 Requirements](#-requirements)
- [🖥️ Supported Systems](#️-supported-systems)
- [🤝 Contributing](#-contributing)
- [📜 License](#-license)
- [⚖️ Disclaimer](#️-disclaimer)

---

## ✅ Quick Start

Run this inside your **CloudPanel VM** as `root`:

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/hjongedijk/cloudpanel-alternative-disk/main/move-home-to-new-disk.sh)"
```

Or, if you are not logged in as root:

```bash
curl -fsSL https://raw.githubusercontent.com/hjongedijk/cloudpanel-alternative-disk/main/move-home-to-new-disk.sh | sudo bash
```

The script will show an interactive disk selection menu.

Example:

```text
Available disks:
================
 1) /dev/sda     Size: 32G      FSType: -        Mounts: /             Model: QEMU HARDDISK
 2) /dev/sdb     Size: 100G     FSType: -        Mounts: -             Model: QEMU HARDDISK

Select the disk number to FORMAT and use for /home:
```

Select the disk you want to use for `/home`.

You must type:

```text
YES
```

to confirm formatting.

---

## 🧰 What the script does

The script is interactive and performs safety checks where possible.

1. 📋 Shows all available disks using `lsblk`  
2. 💽 Lets you select the disk to use for `/home`  
3. 🛑 Refuses to continue if the selected disk appears to be mounted  
4. ⚠️ Warns that the selected disk will be erased  
5. 📦 Backs up the current `/home` directory to:

   ```text
   /root/home_backup_before_disk_move
   ```

6. 🧹 Wipes old filesystem signatures using `wipefs`, if available  
7. 🧱 Formats the selected disk as `ext4`  
8. 🔎 Gets the new filesystem UUID with `blkid`  
9. 📁 Temporarily mounts the new disk to:

   ```text
   /mnt/new-home
   ```

10. 🔁 Copies the old `/home` data to the new disk using `rsync`  
11. 📝 Backs up `/etc/fstab`  
12. 🧷 Removes existing `/home` mount entries from `/etc/fstab`  
13. ✅ Adds a new UUID-based `/home` mount entry  
14. 🔄 Runs `mount -a` to test the new mount  
15. 🔐 Fixes CloudPanel ownership if folders exist:

   ```bash
   chown -R clp:clp /home/clp/
   chown -R mysql:mysql /home/mysql/
   ```

16. 📊 Shows final disk information and verification commands  

---

## ⚠️ Notes & Warnings

- This script will **erase all data** on the selected disk.
- Make sure you select the correct disk.
- Do **not** select your root disk.
- Always check your disks before continuing.
- The script uses a UUID-based `/etc/fstab` entry instead of `/dev/sdb`.
- Device names like `/dev/sda`, `/dev/sdb`, and `/dev/sdc` can change after reboot.
- For CloudPanel, `/home` is critical because website data is stored there.
- This script does **not** use `nofail`, because starting CloudPanel with an empty `/home` can cause confusion or data problems.
- **Security Reminder:** Always review and understand scripts before executing them on your server. Do not blindly run one-liners from the internet without inspection.

Before running the script, you can inspect disks manually:

```bash
lsblk -o NAME,SIZE,FSTYPE,TYPE,MOUNTPOINTS,UUID,MODEL
```

Example:

```text
NAME    SIZE FSTYPE TYPE MOUNTPOINTS UUID                                 MODEL
sda      32G        disk
├─sda1   32G ext4   part /           abcdef12-3456-7890-abcd-ef1234567890
sdb     100G        disk
```

In this example, `/dev/sdb` is likely the new empty disk.

---

## 📋 Example Workflow

1. Add a new disk to your CloudPanel VM.  
2. Boot the VM.  
3. Log in as `root`.  
4. Run the script:

   ```bash
   bash -c "$(curl -fsSL https://raw.githubusercontent.com/hjongedijk/cloudpanel-alternative-disk/main/move-home-to-new-disk.sh)"
   ```

5. Review the disk overview.  
6. Select the new disk from the menu.  
7. Type `YES` to confirm formatting.  
8. Wait for the script to:
   - back up `/home`
   - format the new disk
   - copy the data
   - update `/etc/fstab`
   - mount the new disk as `/home`
9. Reboot the VM.  
10. Verify that `/home` is mounted from the new disk.  

---

## 💾 fstab Mount Configuration

The script adds a UUID-based `/etc/fstab` entry.

Example:

```fstab
UUID=36bdeaa2-2f32-468a-a4de-3abbab880a0a /home ext4 defaults,x-systemd.device-timeout=180s 0 2
```

This is better than using:

```fstab
/dev/sdb /home ext4 defaults 0 2
```

Because `/dev/sdb` can change after reboot.

For example, the disk may appear as `/dev/sdb` during setup but later become `/dev/sda`.

The UUID stays the same.

---

## 🧪 Verify After Reboot

After rebooting, check that `/home` is mounted:

```bash
findmnt /home
```

Example output:

```text
TARGET SOURCE   FSTYPE OPTIONS
/home  /dev/sdb ext4   rw,relatime
```

The source can be `/dev/sda`, `/dev/sdb`, or another device name.  
That is fine as long as `/etc/fstab` uses the correct UUID.

Check disk usage:

```bash
df -h /home
```

Check the `/home` contents:

```bash
ls -lah /home
```

You can also verify the UUID:

```bash
blkid
```

And check the active `/etc/fstab` entry:

```bash
cat /etc/fstab
```

---

## 🧯 Recovery Notes

If something goes wrong, boot the VM into rescue mode and check:

```bash
lsblk -f
cat /etc/fstab
findmnt /home
```

You can temporarily disable the `/home` mount by commenting out the line in `/etc/fstab`.

Example:

```fstab
# UUID=36bdeaa2-2f32-468a-a4de-3abbab880a0a /home ext4 defaults,x-systemd.device-timeout=180s 0 2
```

Then reboot.

The script stores a backup of the old `/home` directory here:

```text
/root/home_backup_before_disk_move
```

Do not remove this backup until you have rebooted and confirmed CloudPanel works correctly.

---

## 📦 Requirements

The script expects these tools to be available:

- `bash`
- `lsblk`
- `findmnt`
- `blkid`
- `mkfs.ext4`
- `mount`
- `umount`
- `rsync`
- `sed`
- `awk`
- `grep`
- `df`

On Debian/Ubuntu, install missing tools with:

```bash
sudo apt update
sudo apt install -y rsync e2fsprogs util-linux
```

---

## 🖥️ Supported Systems

Tested/intended for:

- Debian
- Ubuntu
- CloudPanel servers
- Proxmox VMs with an additional virtual disk

The additional disk can be:

- local storage
- virtual disk
- SAN-backed disk
- iSCSI-backed disk on the Proxmox host

If iSCSI is handled by the Proxmox host and attached to the VM as a normal virtual disk, the Linux VM does **not** need `_netdev` or `open-iscsi.service` in `/etc/fstab`.

Proxmox handles the storage connection.  
Inside the VM, the disk appears as a normal Linux block device.

---

## 🤝 Contributing

Contributions are welcome!

- 🪄 **Fork** the repository  
- 🌱 **Create** a feature branch (`git checkout -b feature/my-change`)  
- 💾 **Commit** your changes (`git commit -m "Add my feature"`)  
- 📤 **Push** the branch (`git push origin feature/my-change`)  
- 🔀 **Open a Pull Request**  

Please keep contributions focused and clearly describe what your change improves.

---

## 📜 License

This project is licensed under the **MIT License** — see the [LICENSE](./LICENSE) file for details.

You are free to use, modify, and distribute it, provided the license terms are respected.

---

## ⚖️ Disclaimer

This project is provided **as-is** without warranty of any kind.

The author(s) are **not responsible for any damage, data loss, misconfiguration, downtime, or security issues** resulting from the use of these scripts.

By using this repository, you agree that **you run all scripts at your own risk** and that you are responsible for reviewing them before execution.
