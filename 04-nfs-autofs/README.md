# 04-nfs-autofs: Sharing the Department Data with NFS and autofs

**Project:** RHEL 10 "company server" lab, built in stages to practice RHCSA (EX200) skills
**Stage:** 04 of the project, completed and verified after reboot
**Hosts:** `server.lab.local` (192.168.56.10, NFS server) and `client.lab.local` (192.168.56.11, NFS client), RHEL 10.1
**Depends on:** [02-users](../02-users/README.md) (matching UIDs/GIDs, setgid, umask) and [03-storage](../03-storage/README.md) (`/srv/dept` on its own volume)

The server exports `/srv/dept` over NFS. The client first mounts it by hand, then through **autofs**, which mounts the share on demand and unmounts it when idle.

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

| Item | Server | Client |
|------|--------|--------|
| Role | exports `/srv/dept` | uses it |
| Service | `nfs-server` | `autofs` |
| Network access | firewall service `nfs` (TCP 2049) | none needed |
| Path | `/srv/dept` | `/mnt/dept` (manual), `/shared/dept` (autofs) |

The export is limited to the lab network `192.168.56.0/24` with `rw,sync`. The default `root_squash` stays on.

NFS with default security (`sec=sys`) identifies users by **numeric UID/GID**. This is why stage 02 created the same users and groups, with the same numbers, on both hosts. Three earlier mechanisms work together on every file created over NFS:

```
UID/GID match on both hosts   -> the owner is the same user on both sides
setgid on the server directory -> the file gets the directory's group (ops)
umask 002 login script on the client -> the group can write (rw-rw-r--)
```

## Implementation

### 1. Server: install and enable NFS

```bash
sudo dnf --disablerepo='rhel-*' install -y nfs-utils    # see troubleshooting entry 1
sudo systemctl enable --now nfs-server
```

### 2. Server: export the directory

`/etc/exports.d/dept.exports`:

```
/srv/dept 192.168.56.0/24(rw,sync)
```

```bash
sudo exportfs -rav        # (re)export everything and show it
sudo exportfs -v          # show the active exports
sudo firewall-cmd --permanent --add-service=nfs
sudo firewall-cmd --reload
ss -tln | grep 2049       # NFS is listening
```

`exportfs -v` shows what is **actually active**, including `root_squash`.

### 3. Client: manual mount

```bash
sudo dnf --disablerepo='rhel-*' install -y nfs-utils
sudo mkdir /mnt/dept
sudo mount -t nfs server:/srv/dept /mnt/dept
findmnt /mnt/dept                                  # type nfs4
su - dev1 -c 'touch /mnt/dept/ops/g.txt'
su - dev1 -c 'ls -l /mnt/dept/ops'
```

Result: `g.txt` is owned by `dev1`, has group `ops` and mode `rw-rw-r--`. A manual mount does **not** survive a reboot.

### 4. Client: autofs (indirect map)

```bash
sudo umount /mnt/dept
sudo dnf --disablerepo='rhel-*' install -y autofs
```

`/etc/auto.master.d/dept.autofs` (the file name must end in `.autofs`):

```
/shared /etc/auto.dept --timeout=30
```

`/etc/auto.dept`:

```
dept -rw,sync,fstype=nfs4 server:/srv/dept
```

```bash
sudo systemctl enable --now autofs
ls /shared                  # empty: nothing is mounted yet
ls /shared/dept             # triggers the mount
findmnt /shared/dept
sleep 40 && findmnt /shared/dept    # empty again: idle unmount
```

`--timeout=30` unmounts after 30 seconds of inactivity (the installed default in `/etc/autofs.conf` is 300). `ls /shared` stays empty because `browse_mode = no`: map keys appear only when accessed.

## Verification

All checks repeated after rebooting **both** hosts (the server first).

| Check | Command | Expected | Result |
|-------|---------|----------|--------|
| NFS service on boot | `systemctl is-active nfs-server` | `active` | Pass |
| Export is active | `sudo exportfs -v` | `/srv/dept` to `192.168.56.0/24` | Pass |
| Data volume mounted | `findmnt /srv/dept` | `vg_data-lv_dept` | Pass |
| autofs on boot | `systemctl is-enabled autofs`, `is-active autofs` | `enabled`, `active` | Pass |
| Nothing mounted at rest | `findmnt /shared/dept` | empty | Pass |
| On-demand mount | `ls /shared/dept` then `findmnt` | `nfs4` mount appears | Pass |
| Write as `dev1` | `touch /shared/dept/ops/i.txt` | owner `dev1`, group `ops`, `rw-rw-r--` | Pass |
| Idle unmount | `sleep 40`, then `findmnt` | empty | Pass |
| `root_squash` | `sudo ls /mnt/dept/ops` | `Permission denied` | Pass |

---

## Troubleshooting log

### 1. `GPG check FAILED` when installing nfs-utils

- **Symptom:** `dnf install nfs-utils` tried to upgrade 11 SELinux packages as well and ended with `Error: GPG check FAILED`. Nothing was installed. Later, `systemctl enable --now nfs-server` returned `Unit nfs-server.service does not exist`, because the package was never installed.
- **Cause:** Updated packages from the official repositories were signed with a newer Red Hat key than the one in the installed `redhat-release` key file. The same failure had appeared in stage 01 (Flatpak).
- **Attempted fix:** Red Hat's bug tracker suggests `sudo dnf update redhat-release` first. It did **not** work on these hosts.
- **Workaround:** Use only the local ISO repositories for this command: `dnf --disablerepo='rhel-*' install ...`.
- **Trade-off:** The local repositories use `gpgcheck=0`, so these packages are installed without a signature check. This is acceptable only in an isolated lab. `--nogpgcheck` was never used on the official repositories.
- **Open item:** The root cause of the key mismatch on these hosts was not fully resolved.

### 2. `mount.nfs: access denied by server`

- **Symptom:** Every mount attempt from the client failed, although the service was running, the firewall allowed `nfs`, and port 2049 was listening.
- **Cause:** The export file contained `19.168.56.0/24` instead of `192.168.56.0/24`. The client address (192.168.56.11) was not inside the allowed network.
- **Diagnosis:** `sudo exportfs -v` shows what is active, and it showed the wrong network. Comparing it with the client's IP found the mistake.
- **Fix:** Correct the network in the file and run `sudo exportfs -rav`. The next mount worked.
- **Reading NFS mount errors:**

  ```
  timed out / no route to host  -> network or firewall
  connection refused            -> the service is not running
  access denied by server       -> missing export, or the client is not allowed
  No such file or directory     -> wrong path, or the share is not mounted
  Permission denied (after mount) -> file permissions, not NFS access
  ```

### 3. A broken `tee` command overwrote the export file

- **Symptom:** The export file was entered with `sudo tee /etc/exports.d/dept.exports` and the heredoc pasted on the following lines. The typed lines became the file content.
- **Cause:** Without the `<<'EOF'` on the same command, `tee` read from the keyboard. `tee` without `-a` overwrites the whole file.
- **Fix:** Re-ran the command with the heredoc, and checked the result with `cat`.
- **Takeaway:** Always `cat` a file after writing it.

### 4. "No such file or directory" versus "Permission denied"

- **Observation:** `ls /mnt/dept/ops` first failed with `No such file or directory`, and later with `Permission denied`.
- **Cause:** The first time the share was not mounted (a manual mount does not survive a reboot), so `/mnt/dept` was an empty local folder. The second time the share was mounted, and access was refused.
- **Takeaway:** The two errors mean different things. This is also the reason to use autofs or an `fstab` entry.

### 5. `root_squash` blocked root on the client

- **Symptom:** `sudo ls /mnt/dept/ops` on the client returned `Permission denied`, while `dev1` could read it.
- **Cause:** `root_squash` (the default) maps root from the client to the unprivileged user `nobody` on the server. `nobody` has no access to a `770` directory owned by `root:ops`.
- **Takeaway:** This is a protection, not a fault. `no_root_squash` would remove it and should be avoided.

### 6. `su - dev1 -c 'sudo mount ...'` failed

- **Symptom:** `sudo: a terminal is required to read the password`.
- **Cause:** `dev1` has no `sudo` rights on the client (the rule from stage 02 exists only on the server), and `su -c` provides no terminal for a password prompt. Mounting needs root anyway.

### 7. autofs map files

- **Observation:** The master map first contained a typo (`/etc/suto.dept`), and the map file `/etc/auto.dept` did not exist yet. Both were found with `cat` and `ls` and fixed **before** the service was started.
- **Takeaway:** autofs reads the maps when it starts. After changing a map, check the log with `journalctl -u autofs`.

---

## Minor command-line slips

| Typed | Problem | Correct |
|-------|---------|---------|
| `car` | Misspelled `cat` | `cat` |
| `rmp -q` | Misspelled `rpm` | `rpm -q` |
| `/etc/suto.dept` | Typo in the master map | `/etc/auto.dept` |
| `echo <<EOF` | Heredoc with no content to write | `tee FILE <<'EOF'` |

## Lessons learned

1. `exportfs -v` shows what is really exported. Compare it with the client's IP when a mount is denied.
2. An NFS error message tells you which layer to check: network, service, export list or file permissions.
3. Identical UIDs/GIDs on both hosts are the foundation of NFS access control.
4. `root_squash` is a protection. Root on a client is not root on the server.
5. A manual mount is temporary. Use autofs or `/etc/fstab` for anything that must come back.
6. autofs mounts on demand and unmounts when idle, so a client does not hang at boot if the server is down.
7. Check a file after writing it, especially when a heredoc is involved.
8. Do not bypass package signature verification to get past an error.

## RHCSA objectives practiced

- Mount and unmount network file systems using NFS
- Configure autofs with an indirect map
- Configure firewall settings with `firewall-cmd` (service `nfs`)
- Verify listening ports with `ss`
- Use `systemctl enable --now` for persistent services
- Understand user and group identification across hosts

## Security notes

- The export is restricted to the lab subnet. Never export to `*`.
- `root_squash` was kept on. Do not use `no_root_squash` unless there is a documented reason.
- `gpgcheck=0` on the local ISO repositories is acceptable only in an isolated lab.
- No credentials appear in this repository.

## Next stage

`05-selinux-firewall-web`: an Apache web server on a non-standard port and a custom content directory, with SELinux enforcing and the firewall on.
