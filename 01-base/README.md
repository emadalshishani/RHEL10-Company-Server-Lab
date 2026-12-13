# 01-base: Hostnames, Network, Local Repository, Flatpak and SSH Keys

**Project:** RHEL 10 "company server" lab, built in stages to practice RHCSA (EX200) skills
**Stage:** 01 of the project, completed and verified after reboot
**Platform:** Two RHEL 10.1 virtual machines on Oracle VirtualBox

This stage builds the foundation every later stage depends on: a two-host network with stable names, a package source that works without internet, Flatpak, and key-based SSH. Each step was verified, and every configuration was confirmed to survive a reboot.

---

## Table of contents

1. [Topology](#topology)
2. [Environment](#environment)
3. [Implementation](#implementation)
4. [Verification](#verification)
5. [Troubleshooting log](#troubleshooting-log)
6. [Minor command-line slips](#minor-command-line-slips)
7. [Lessons learned](#lessons-learned)
8. [RHCSA objectives practiced](#rhcsa-objectives-practiced)
9. [Security notes](#security-notes)
10. [Next stage](#next-stage)

---

## Topology

| Host | Role | VirtualBox VM | IPv4 (enp0s8) | IPv6 (enp0s8) |
|------|------|---------------|---------------|---------------|
| `server.lab.local` | Server | VM2 | 192.168.56.10/24 | fd00::10/64 |
| `client.lab.local` | Client | VM1 | 192.168.56.11/24 | fd00::11/64 |

Each VM has two network adapters:

| Adapter | Linux device | VirtualBox mode | Purpose |
|---------|--------------|-----------------|---------|
| Adapter 1 | `enp0s3` | NAT | Internet access (10.0.2.15/24) |
| Adapter 2 | `enp0s8` | Host-only (192.168.56.0/24) | Traffic between the two VMs and the host |

Hosts are named by **role**, not by VM number. The VM numbering and the IP numbering did not line up (VM1 has `.11`, VM2 has `.10`), and role-based names avoid that confusion in every later stage.

## Environment

- OS: Red Hat Enterprise Linux 10.1 on both hosts
- Kernel: 6.12.0-124.8.1.el10_1.x86_64
- Hypervisor: Oracle VirtualBox (host: Windows)
- Installation media: RHEL 10.1 DVD ISO attached to the virtual optical drive
- Regular user on both hosts: `student` (with sudo)

## Implementation

### 1. Static connection on the Host-only adapter

Run on both hosts (IPv4 and IPv6 values differ per host, shown for `server`):

```bash
sudo nmcli con add type ethernet ifname enp0s8 con-name lab \
  ipv4.method manual ipv4.addresses 192.168.56.10/24 \
  ipv6.method manual ipv6.addresses fd00::10/64
sudo nmcli con up lab
```

On `client`, use `192.168.56.11/24` and `fd00::11/64`. `nmcli con add` was used instead of `con mod` because the new adapter had no connection profile yet. The profile is stored in `/etc/NetworkManager/system-connections/lab.nmconnection` and autoconnects at boot.

### 2. Hostnames and name resolution

```bash
# server
sudo hostnamectl set-hostname server.lab.local
# client
sudo hostnamectl set-hostname client.lab.local
```

On both hosts, static entries were added to `/etc/hosts`. `tee -a` is used because with `sudo echo ... >> file` the redirection runs as the unprivileged user and fails with "Permission denied":

```bash
echo "192.168.56.10 server.lab.local server" | sudo tee -a /etc/hosts
echo "192.168.56.11 client.lab.local client" | sudo tee -a /etc/hosts
```

### 3. Local package repository from the installation ISO

The ISO is mounted persistently through `/etc/fstab`:

```bash
sudo mkdir -p /mnt/iso
echo "/dev/sr0 /mnt/iso iso9660 defaults,nofail 0 0" | sudo tee -a /etc/fstab
sudo systemctl daemon-reload
sudo mount -a
findmnt /mnt/iso
```

`nofail` keeps the host booting if the ISO is detached. The `fstab` entry is always tested with `mount -a` before any reboot.

Repository definition, `/etc/yum.repos.d/local.repo`:

```ini
[BaseOS]
name=BaseOS
baseurl=file:///mnt/iso/BaseOS
enabled=1
gpgcheck=0

[AppStream]
name=AppStream
baseurl=file:///mnt/iso/AppStream
enabled=1
gpgcheck=0
```

```bash
sudo dnf clean all
sudo dnf repolist
```

`gpgcheck=0` is acceptable for an isolated lab only; see [Security notes](#security-notes).

### 4. Flatpak

Flatpak was already installed (1.16.0). The preconfigured `rhel` remote was used, and the full lifecycle was exercised:

```bash
flatpak remotes -d
flatpak remote-ls rhel
flatpak install --system rhel com.redhat.Platform//el10
flatpak list
sudo flatpak uninstall com.redhat.Platform//el10
```

Remote syntax for adding a new source (practiced for the exam):

```bash
sudo flatpak remote-add --if-not-exists <name> <url>
```

### 5. SSH key authentication (client to server)

On `client`:

```bash
ssh-keygen -t ed25519
ssh-copy-id student@server
ssh student@server
```

The host key fingerprint presented by `ssh-copy-id` was compared against the fingerprint read directly on the server (`ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub`) before accepting it, so the first connection was not trusted blindly.

## Verification

All checks were repeated after `sudo reboot` on both hosts, with no manual intervention:

| Check | Command | Expected result | Result |
|-------|---------|-----------------|--------|
| Hostname | `hostnamectl` | `server.lab.local` / `client.lab.local` | Pass |
| Addresses | `ip -br a` | `enp0s8` UP with the lab address | Pass |
| Name resolution | `ping -c2 server` / `ping -c2 client` | 0% packet loss | Pass |
| Internet via NAT | `ping -c2 8.8.8.8` | Replies | Pass |
| ISO mount | `findmnt /mnt/iso` | `/dev/sr0` on `/mnt/iso` | Pass |
| Repositories | `dnf repolist` | `BaseOS`, `AppStream` present | Pass |
| Unique identity | `cat /etc/machine-id` | Different on each host | Pass |
| Key login | `ssh student@server` from client | No password prompt | Pass |

Evidence that the local repository was actually used: when `libXt` and `libXmu` were installed, the `Repository` column showed `AppStream` (the local repo), not the long official `rhel-10-for-x86_64-appstream-rpms` name.

---

## Troubleshooting log

Each entry lists the symptom, the root cause, the fix and the takeaway.

### 1. Identical hostnames on both VMs

- **Symptom:** Both terminals showed `student@Server1`, making it easy to run a command on the wrong host.
- **Root cause:** VM2 was cloned from VM1 and kept the same hostname.
- **Fix:** Renamed by role with `hostnamectl set-hostname`, then started a new shell with `exec bash`.
- **Takeaway:** Set a distinct hostname immediately after cloning, before any other work.

### 2. Cloned VM shared machine-id and SSH host keys

- **Symptom:** `hostnamectl` showed the same `Machine ID` on both hosts.
- **Root cause:** Cloning copied `/etc/machine-id` and the host keys in `/etc/ssh/ssh_host_*`. Duplicate machine IDs can cause identity conflicts, and duplicate host keys defeat the purpose of host authentication.
- **Fix (on client):**

  ```bash
  sudo rm /etc/machine-id
  sudo systemd-machine-id-setup
  sudo rm /etc/ssh/ssh_host_*
  sudo ssh-keygen -A
  sudo systemctl restart sshd
  sudo reboot
  ```

- **Verification:** machine IDs differ after reboot, and the ED25519 host key fingerprints differ between the hosts.
- **Takeaway:** A cloned VM is not a new machine until its identity is regenerated.

### 3. ISO not mounted on server because of a typo in /etc/fstab

- **Symptom:** On `server`, `lsblk` showed `sr0` with no mount point and `/mnt/iso` was empty. On `client` the same setup worked.
- **Root cause:** The `fstab` line on `server` contained `defaluts` instead of `defaults`. The `nofail` option let the host boot normally, so the error stayed hidden.
- **Fix:**

  ```bash
  sudo sed -i 's/defaluts/defaults/' /etc/fstab
  sudo systemctl daemon-reload
  sudo mount -a
  findmnt /mnt/iso
  ```

- **Takeaway:** Always run `mount -a` after editing `fstab`, and never rely on a clean boot as proof that an `fstab` line is valid. `nofail` suppresses boot errors, so it also hides typos.

### 4. sed errors while fixing the fstab typo

- **Symptom:** Two failed attempts before the fix worked.
  - `sed: -e expression #1, char 19: unterminated 's' command`
  - `sed: couldn't open temporary file /etc/sedXXXX: Permission denied`
- **Root cause:** The first command was missing the closing `/` of the substitution (`s/old/new` instead of `s/old/new/`). The second ran without `sudo`, and `-i` needs write access to `/etc`.
- **Fix:** `sudo sed -i 's/defaluts/defaults/' /etc/fstab`
- **Takeaway:** Preview a `sed` substitution first by running it without `-i`, and keep a backup (`sudo cp /etc/fstab /etc/fstab.bak`) before editing system files.

### 5. Weak first test of the local repository

- **Symptom:** `dnf install -y tree` finished with "already installed" and proved nothing.
- **Root cause:** The test package was already present, and the official subscription repositories were also enabled, so a successful install does not show which repository served it.
- **Fix:** Used the `Repository` column of a real install (`libXt`, `libXmu`) as evidence. A stricter test is to disable the official repos for one command and install a package that is not yet present:

  ```bash
  sudo dnf --disablerepo='rhel-*' install -y <package>
  ```

- **Takeaway:** A good test must be able to fail. Verify that the thing under test is the thing that did the work.

### 6. Flatpak install failed: "Cannot autolaunch D-Bus without X11 $DISPLAY"

- **Symptom:** `sudo flatpak install ...` failed immediately, and `flatpak list` stayed empty.
- **Root cause:** The command ran in a shell without a desktop D-Bus session (`XDG_SESSION_TYPE` was `tty`), and `sudo` also clears the session environment.
- **Fix:** Opened a terminal inside the desktop session (`XDG_SESSION_TYPE=wayland`) and ran the command without `sudo` using `--system`. Authorization is then handled through polkit.
- **Takeaway:** Flatpak depends on the user's D-Bus session. Check the session type before debugging the remote.

### 7. GPG check failed when dnf tried to upgrade packages

- **Symptom:** `sudo dnf install -y flatpak` tried to upgrade 14 packages (flatpak, SELinux policy and related libraries) and ended with `Error: GPG check FAILED`. No packages were installed or changed.
- **Root cause:** Flatpak was already installed, so the command only triggered an upgrade from the official repositories. The signature check failed with the keys installed on the system. The exact reason was **not investigated**.
- **Decision:** The upgrade was not needed for this stage, so it was skipped. `--nogpgcheck` was deliberately **not** used, because bypassing signature verification on security-related packages is not an acceptable workaround.
- **Open item:** Investigate the key mismatch if system updates are needed later.

### 8. Flatpak remote depends on the internet and a registry login

- **Observation:** The `rhel` remote points to `oci+https://flatpaks.redhat.io/rhel/`, so it does **not** use the ISO. Installing from it prompted for Red Hat registry credentials.
- **Impact:** This part of the lab needs internet access and a Red Hat account. The ISO contains a `Flatpaks` directory in OCI layout (`blobs`, `index.json`, `oci-layout`), but using it as a local remote was not attempted.
- **Takeaway:** Do not assume a remote is local because the media contains similar content. Check the URL with `flatpak remotes -d`.

### 9. Shared clipboard not available in the VMs

- **Symptom:** Copy and paste between Windows and the VMs did not work.
- **Root cause:** VirtualBox Guest Additions are not installed in the guests (`lsmod | grep vbox` returned nothing and `VBoxClient` was not found). Installing `libXt` and `libXmu` alone does not provide this.
- **Decision:** Installing the Guest Additions was out of scope for this stage. Commands are entered over SSH from the Windows host terminal, which also matches how servers are managed in practice.

---

## Minor command-line slips

These did not affect the system but are recorded for completeness.

| Typed | Problem | Correct |
|-------|---------|---------|
| `execbash` | Missing space | `exec bash` |
| `ip -bt a` | Wrong option | `ip -br a` |
| `flatpak install --system rehl ...` | Remote name misspelled | `rhel` |
| `ls /mnt/iso/Flatpaks/ head` | Missing pipe, `head` treated as a filename | `ls /mnt/iso/Flatpaks/ \| head` |
| `grep lab /etc/hpopsts` | Misspelled path | `grep lab /etc/hosts` |
| `mount /dev/sr0 /mnt/iso` | Needs privileges | `sudo mount ...` |

## Lessons learned

1. Cloning is not provisioning: regenerate hostname, machine-id and SSH host keys.
2. Verify after reboot, not just after the command. Persistent and runtime configuration are different things.
3. `nofail` and similar options can hide faults. Test `fstab` entries with `mount -a`.
4. A passing test must be able to fail, and it must prove the intended component did the work.
5. Do not bypass signature verification to get past an error; skip the unnecessary action instead.
6. Name hosts by role to avoid mixing up numbering schemes.
7. Document unsolved issues as open items instead of hiding them.

## RHCSA objectives practiced

- Configure IPv4 and IPv6 addresses and hostname resolution (`nmcli`, `hostnamectl`, `/etc/hosts`)
- Access the shell and use SSH key-based authentication
- Configure access to RPM repositories and install packages with `dnf`
- Manage Flatpak remotes and applications
- Mount a file system persistently with `/etc/fstab`
- Confirm that configuration persists across reboot

## Security notes

- `gpgcheck=0` on the local repository is for this isolated lab only. In production, keep `gpgcheck=1` and import the vendor key.
- No private keys, passwords, registry credentials or subscription details are stored in this repository. Anything containing a username or secret was left out of the screenshots.
- Never commit `~/.ssh/id_*` (private keys) or disk images. Suggested `.gitignore`:

  ```
  *.vdi
  *.vmdk
  *.ova
  id_*
  !id_*.pub
  ```

## Next stage

`02-users`: department groups (`dev`, `ops`, `hr`), shared directories with setgid, password aging, sudo rules and umask.
