# RHEL 10 Company Server Lab

A staged, hands-on RHEL 10.1 environment for practicing RHCSA (EX200) administration tasks across two virtual machines.

## Lab environment

| Component | Details |
|---|---|
| Operating system | Red Hat Enterprise Linux 10.1 |
| Virtualization | Oracle VirtualBox on Windows |
| Hosts | server.lab.local and client.lab.local |
| Lab network | VirtualBox Host-only network, 192.168.56.0/24 |
| Server address | 192.168.56.10/24 |
| Client address | 192.168.56.11/24 |

Each VM also has a NAT adapter for internet access. The Host-only adapter provides communication between the lab hosts.

## Topology

| Hostname | Role | VM | Host-only IPv4 |
|---|---|---|---|
| server.lab.local | Server | VM2 | 192.168.56.10/24 |
| client.lab.local | Client | VM1 | 192.168.56.11/24 |

## Progress

| Stage | Directory | Scope | Status |
|---|---|---|---|
| 01 | [01-base](01-base/README.md) | Hostnames, network, local package repository, Flatpak and SSH keys | Completed and verified after reboot |
| 02 | [02-users](02-users/README.md) | Users, groups, password aging, sudo and shared department directories | Completed and verified after reboot |
| 03 | [03-storage](03-storage/README.md) | GPT partitions, LVM, XFS, persistent mounts, online volume growth and swap | Completed and verified after reboot |
| 04 | [04-nfs-autofs](04-nfs-autofs/README.md) | NFS exports, client mounts, autofs indirect maps and NFS access controls | Completed and verified after reboot |
| 05 | [05-selinux-firewall-web](05-selinux-firewall-web/README.md) | Apache on TCP 8081, SELinux port and file labels, and firewalld | Completed and verified after reboot |

## Repository layout

- 01-base/README.md — implementation notes, verification, troubleshooting and RHCSA objectives for the base stage.
- 01-base/configs/etc/hosts — lab host-name mappings.
- 01-base/configs/etc/yum.repos.d/local.repo — ISO-backed BaseOS and AppStream repository definition.
- 02-users/README.md — implementation notes, verification, troubleshooting and RHCSA objectives for user and group administration.
- 02-users/configs/etc/profile.d/dept-umask.sh — department-member default umask.
- 02-users/configs/etc/sudoers.d/ops — delegated sudo rule used in the lab.
- 03-storage/README.md — implementation notes, verification, troubleshooting and RHCSA objectives for storage management.
- 04-nfs-autofs/README.md — implementation notes, verification, troubleshooting and RHCSA objectives for NFS and autofs.
- 05-selinux-firewall-web/README.md — implementation notes, verification, troubleshooting and RHCSA objectives for SELinux, firewalld and Apache.

The files under each stage's configs directory are reference configuration snippets for this lab. They are not automatically installed on a system.

## Next stage

`06-operations`: scheduled jobs with `cron` and `at`, `systemd` timers, time synchronization with `chrony`, and persistent journal logs.

## Security notes

This is an isolated learning environment. The local repository's gpgcheck setting and the broad sudo rule for the ops group are lab choices, not production recommendations. Do not commit passwords, private SSH keys, virtual-machine disk images or subscription credentials.
