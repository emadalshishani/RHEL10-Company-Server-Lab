# 03-storage: Partitions, LVM, XFS, Persistent Mounts, Online Growth and Swap

**Project:** RHEL 10 "company server" lab, built in stages to practice RHCSA (EX200) skills
**Stage:** 03 of the project, completed and verified after reboot
**Host:** `server.lab.local` (192.168.56.10), RHEL 10.1
**Depends on:** [01-base](../01-base/README.md), [02-users](../02-users/README.md)

The department data created in stage 02 is moved onto its own logical volume, which is then grown online across two disks. A dedicated swap partition is added at the end. Every change is made persistent and verified after a reboot.

---

## Table of contents

1. [Design](#design)
2. [Implementation](#implementation)
3. [Verification](#verification)
4. [Troubleshooting log](#troubleshooting-log)
5. [Minor command-line slips](#minor-command-line-slips)
6. [Lessons learned](#lessons-learned)
7. [RHCSA objectives practiced](#rhcsa-objectives-practiced)
8. [Security notes](#security-notes)
9. [Next stage](#next-stage)

---

## Design

Three virtual disks were added to the server in VirtualBox (SATA controller, VDI files):

| Disk | Size | Partition | Use |
|------|------|-----------|-----|
| `/dev/sdb` | 2 GB | `sdb1` (name `dept-data`, LVM) | PV of `vg_data` |
| `/dev/sdc` | 2 GB | `sdc1` (name `dept-data2`, LVM) | added to `vg_data` later |
| `/dev/sdd` | 1 GB | `sdd1` (name `swap1`, linux-swap) | extra swap |

Layers used for the department data:

```
sdb1 + sdc1  ->  PV  ->  VG vg_data  ->  LV lv_dept  ->  XFS  ->  mounted on /srv/dept
```

The system disk (`sda`, volume group `rhel`) was never modified. Disk names are specific to this VM and were always confirmed with `lsblk` before running destructive commands.

## Implementation

### 1. GPT partition for LVM

```bash
sudo parted /dev/sdb mklabel gpt
sudo parted /dev/sdb mkpart dept-data 1MiB 100%
sudo parted /dev/sdb set 1 lvm on
sudo parted /dev/sdb print
```

`parted` applies changes immediately and without confirmation. On GPT, the word after `mkpart` is the partition **name**. Starting at 1 MiB keeps the partition aligned.

### 2. LVM and XFS

```bash
sudo pvcreate /dev/sdb1
sudo vgcreate vg_data /dev/sdb1
sudo lvcreate -n lv_dept -L 1G vg_data
sudo mkfs.xfs /dev/vg_data/lv_dept
```

Only 1 GB of the 2 GB pool was allocated on purpose, to leave room to grow. Inspect with `pvs`, `vgs`, `lvs` (short) or `pvdisplay`, `vgdisplay`, `lvdisplay` (detailed).

### 3. Persistent mount by UUID

```bash
sudo blkid -s UUID -o value /dev/vg_data/lv_dept
echo "UUID=$(sudo blkid -s UUID -o value /dev/vg_data/lv_dept) /mnt/newdept xfs defaults 0 0" | sudo tee -a /etc/fstab
sudo systemctl daemon-reload
sudo umount /mnt/newdept
sudo mount -a
sudo findmnt --verify
```

`umount` followed by `mount -a` proves the `fstab` entry is valid. A reboot proves it is applied at boot. The six `fstab` fields are device, mount point, filesystem type, options, dump flag and `fsck` order (`0` for XFS).

### 4. Migrating the department data to the new volume

Mounting a filesystem on a non-empty directory **hides** its content, so the data was copied first and the mount point switched afterwards:

```bash
sudo cp -a /srv/dept/. /mnt/newdept/        # keeps owners, modes, setgid, labels
sudo umount /mnt/newdept
sudo mv /srv/dept /srv/dept.old             # kept as a rollback copy
sudo mkdir /srv/dept
sudo cp /etc/fstab /etc/fstab.bak
sudo sed -i 's|/mnt/newdept|/srv/dept|' /etc/fstab
sudo systemctl daemon-reload
sudo mount -a
sudo restorecon -Rv /srv/dept
```

After a reboot test, the backup and the temporary mount point were removed:

```bash
sudo rm -r /srv/dept.old
sudo rmdir /mnt/newdept
```

The hiding behavior was demonstrated safely with an in-memory filesystem:

```bash
sudo mount -t tmpfs tmpfs /srv/dept.old     # old content disappears from view
sudo umount /srv/dept.old                   # old content is visible again
```

### 5. Growing the volume online

```bash
sudo parted /dev/sdc mklabel gpt
sudo parted /dev/sdc mkpart dept-data2 1MiB 100%
sudo parted /dev/sdc set 1 lvm on
sudo pvcreate /dev/sdc1
sudo vgextend vg_data /dev/sdc1
sudo lvextend -l +100%FREE -r /dev/vg_data/lv_dept
```

`-r` also grows the filesystem (it runs `xfs_growfs`). The volume went from 1 GiB (256 extents) to 3.99 GiB (1022 extents) while mounted and in use. XFS can be grown but never shrunk.

### 6. Swap

```bash
sudo parted /dev/sdd mklabel gpt
sudo parted /dev/sdd mkpart swap1 linux-swap 1MiB 100%
sudo mkswap /dev/sdd1
sudo swapon /dev/sdd1
echo "UUID=$(sudo blkid -s UUID -o value /dev/sdd1) none swap defaults 0 0" | sudo tee -a /etc/fstab
sudo systemctl daemon-reload
sudo swapoff /dev/sdd1 && sudo swapon -a    # proves the fstab entry works
```

Swap is enabled with `swapon`, not mounted, so `mount -a` does not affect it. Both swap areas are active; the kernel uses the higher priority first (`-2` before `-3`).

## Verification

All checks were repeated after `sudo reboot`.

| Check | Command | Expected | Result |
|-------|---------|----------|--------|
| Volume mounted at boot | `findmnt /srv/dept` | `vg_data-lv_dept` on `/srv/dept` | Pass |
| Data intact | `sudo ls -l /srv/dept/ops` | all test files present | Pass |
| Volume spans two disks | `lsblk` | `lv_dept` (4G) under `sdb1` and `sdc1` | Pass |
| Size | `df -h /srv/dept` | about 4 GB | Pass |
| Pool full | `sudo vgs` | `VFree 0` | Pass |
| Swap active | `swapon --show` | two areas (2G LV, 1022M partition) | Pass |
| Swap total | `free -h` | about 3.0 GiB | Pass |
| setgid and umask still work | create a file as `dev1` in `/srv/dept/ops` | group `ops`, mode `rw-rw-r--` | Pass |
| fstab syntax | `sudo findmnt --verify` | 0 errors | Pass |

---

## Troubleshooting log

### 1. `lvextend -L 500M` refused to run

- **Symptom:** `New size given (125 extents) not larger than existing size (256 extents)`.
- **Cause:** Without `+`, `-L 500M` means "set the final size to 500 MB", which is smaller than the existing 1 GB. LVM refuses and changes nothing.
- **Fix:** Use `-L +500M` to add space, or `-l +100%FREE` to use all free extents.
- **Takeaway:** `+` is the difference between "add" and "set". A shrink request is refused for safety, and XFS cannot shrink at all.

### 2. `parted ... set 1 lvm` without `on`

- **Symptom:** `parted` stopped at an interactive prompt: `New state? [on]/off?`. This happened on both `sdb` and `sdc`.
- **Cause:** The state argument was missing.
- **Fix:** Answer `on`, or write the full form `set 1 lvm on`.

### 3. fstab: a missing `echo` and a forgotten `daemon-reload`

- **Symptom A:** The command `sudo "UUID=..." | sudo tee -a /etc/fstab` printed the `sudo` usage text and the file did not change.
- **Cause A:** `echo` was missing, so the first `sudo` failed. `tee` still ran, but received empty input and appended nothing. This was confirmed with `tail`.
- **Symptom B:** `findmnt --verify` warned `your fstab has been modified, but systemd still uses the old version`.
- **Cause B:** `systemctl daemon-reload` was skipped after editing `fstab`.
- **Takeaway:** After every `fstab` edit: look at the file (`tail`), run `daemon-reload`, then `findmnt --verify`.

### 4. "target specified more than once" warning

- **Symptom:** `findmnt --verify` warned about the target `none`.
- **Cause:** Both swap entries use `none` as their mount point. This is expected for swap and is harmless.

### 5. SELinux label was not what was predicted

- **Observation:** After the data migration, `restorecon -Rv /srv/dept` printed nothing, and `ls -dZ` already showed `var_t`. A fresh XFS root was expected to be unlabeled.
- **Likely cause:** `cp -a /srv/dept/. /mnt/newdept/` also copied the attributes of the top directory itself, including its SELinux label. The modification date of `/mnt/newdept` matched the original directory.
- **Takeaway:** Run `restorecon -Rv` after moving data to a new filesystem anyway; it is cheap and shows whether anything changed.

### 6. Harmless failures

- `mkdir /srv/dept.old/` returned `File exists`. `mkdir` never changes an existing directory, so nothing was damaged.
- VirtualBox 7 has no "Dynamically allocated" menu. It is the **Pre-allocate Full Size** checkbox, left unchecked.

---

## Minor command-line slips

| Typed | Problem | Correct |
|-------|---------|---------|
| `lvmextend` | Wrong command name | `lvextend` |
| `sodu`, `sudp` | Typos for `sudo` (the shell searches for a package and wastes time) | `sudo` |
| `findmnt /mnt/newdept --verify` as a normal user | Needs root to detect the filesystem type | `sudo findmnt --verify` |

## Lessons learned

1. Always identify the target disk with `lsblk` by size and emptiness before running `parted`, `pvcreate` or `mkfs`.
2. `-L +500M` adds, `-L 500M` sets. Read the sign.
3. Mounting on a non-empty directory hides its content, so copy first, switch second, and keep a rollback copy until a reboot test passes.
4. Test every `fstab` change with `mount -a` (or `swapon -a`) and `findmnt --verify` before rebooting.
5. A failed command in a pipeline can still run the next command with empty input. Always inspect the result.
6. LVM with `lvextend -r` grows a mounted XFS filesystem with no downtime.
7. Swap is enabled, not mounted: use `swapon -a`, not `mount -a`.
8. A prediction that turns out wrong is useful information. Record it and find the reason.

## RHCSA objectives practiced

- Create and delete partitions on GPT disks
- Create, extend and inspect physical volumes, volume groups and logical volumes
- Create and mount XFS filesystems, and mount them persistently by UUID
- Extend a logical volume and its filesystem online
- Create, enable and persist swap space
- Restore default SELinux file contexts with `restorecon`
- Diagnose and verify `/etc/fstab` safely

## Security notes

- Partition and volume commands are destructive. Confirm device names before every command.
- No UUIDs of production systems, credentials or keys are stored in this repository.
- Keep `/etc/fstab.bak` until a reboot has proved the new `fstab`.

## Next stage

`04-nfs-autofs`: export `/srv/dept` from the server over NFS, mount it on the client, and automate it with autofs.
