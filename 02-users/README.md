# 02-users: Groups, Users, Password Policy, sudo and Shared Directories

**Project:** RHEL 10 "company server" lab, built in stages to practice RHCSA (EX200) skills
**Stage:** 02 of the project, completed and verified after reboot
**Hosts:** `server.lab.local` (192.168.56.10) and `client.lab.local` (192.168.56.11), RHEL 10.1
**Depends on:** [01-base](../01-base/README.md)

This stage models a small company with three departments. It covers local users and groups, password aging, delegated administration with `sudo`, and shared department directories that work correctly for every member of the team.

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

### Users and groups

| Department | Group (GID) | User (UID) | Extra groups |
|------------|-------------|------------|--------------|
| Development | `dev` (3001) | `dev1` (2001) | `ops` |
| Operations | `ops` (3002) | `ops1` (2002) | none |
| HR | `hr` (3003) | `hr1` (2003) | none |

UIDs and GIDs are set **explicitly and identically on both hosts**. NFS (a later stage) identifies owners by number, not by name, so mismatched IDs would show files as belonging to the wrong person.

### Access model

| Item | Server | Client |
|------|--------|--------|
| Users and groups | yes | yes |
| `sudo` for group `ops` | yes | no |
| `/srv/dept/{dev,ops,hr}` | yes | no |
| `umask 002` for department members | yes | yes |

Configuration is **per host**. `sudoers` rules, group membership and directories are not synchronized between machines.

## Implementation

### 1. Groups and users (both hosts)

```bash
sudo groupadd -g 3001 dev
sudo groupadd -g 3002 ops
sudo groupadd -g 3003 hr

sudo useradd -u 2001 -g dev dev1
sudo useradd -u 2002 -g ops ops1
sudo useradd -u 2003 -g hr  hr1

sudo passwd dev1      # repeated for ops1 and hr1
```

`useradd` creates the home directory by default on RHEL. When root sets a user's password, a weak password produces a `BAD PASSWORD` warning but is still accepted (see [Security notes](#security-notes)).

### 2. Secondary groups

`dev1` also works with the operations team, so it was added to `ops` as a secondary group:

```bash
sudo usermod -aG ops dev1
id dev1
```

`-a` (append) is essential. Without it, `-G` **replaces** the whole list of secondary groups. Removing a user from one group without touching the others:

```bash
sudo gpasswd -d dev1 hr          # or: sudo usermod -rG hr dev1
```

### 3. Password aging

```bash
sudo chage -l dev1                          # view current policy
sudo chage -M 90 -m 7 -W 14 dev1            # max 90 days, min 7, warn 14
sudo chage -d 0 ops1                        # force a change at next login
```

Findings:

- `Password expires` is computed: last change + maximum age (9 Dec 2026 + 90 days = 9 Mar 2027).
- `/etc/login.defs` (`PASS_MAX_DAYS 99999`, `PASS_MIN_DAYS 0`, `PASS_WARN_AGE 7`) only provides defaults for **new** users. Existing users need `chage`.
- `chage -d 0` sets the "last change" field in `/etc/shadow` to `0`, which means "change the password at next login". `su - ops1` then required a new password, and the normal quality rules applied (rejected: same as old password, dictionary check).
- After `ops1` changed the password, only the "last change" date was updated. The policy of `ops1` (max, min, warn) was never changed, so it stayed at the defaults.

### 4. Delegated administration with sudo (server only)

```bash
sudo visudo -f /etc/sudoers.d/ops
```

Content:

```
%ops ALL=(ALL) ALL
```

`%ops` means "members of group ops". `visudo` creates the file with the correct restrictive permissions (`-r--r-----`, root only) and validates the syntax before saving.

Result: `ops1` has full `sudo`. `hr1` has none. `dev1` **also** has full `sudo`, because it is a secondary member of `ops` and `sudo` checks all of a user's groups.

### 5. Shared department directories (server)

```bash
sudo mkdir -p /srv/dept/dev /srv/dept/ops /srv/dept/hr
sudo chgrp dev /srv/dept/dev
sudo chgrp ops /srv/dept/ops
sudo chgrp hr  /srv/dept/hr
sudo chmod 2770 /srv/dept/dev /srv/dept/ops /srv/dept/hr
```

`2770` means: setgid (`2`), owner `rwx`, group `rwx`, others none. Result: `drwxrws---` for each directory, owned by `root` and the department group.

The setgid bit makes new files inherit the **directory's** group instead of the creator's primary group. It does not change files that already exist.

### 6. Default umask for department members (both hosts)

`/etc/profile.d/dept-umask.sh`:

```bash
case " $(id -Gn) " in
  *" dev "*|*" ops "*|*" hr "*) umask 002 ;;
esac
```

- `id -Gn` lists the user's group names; the surrounding spaces prevent partial matches.
- The script runs for **login shells** only (`/etc/profile` sources `/etc/profile.d/*.sh`).
- Setgid decides the **group** of a new file. The umask decides what that group is **allowed to do**. A shared directory needs both.

## Verification

All checks were repeated after `sudo reboot` on both hosts.

| Check | Command | Expected | Result |
|-------|---------|----------|--------|
| Identical IDs on both hosts | `getent passwd dev1 ops1 hr1`, `getent group dev ops hr` | same output on server and client | Pass |
| Secondary group | `id dev1` | `groups=3001(dev),3002(ops)` | Pass |
| Password policy | `sudo chage -l dev1` | max 90, min 7, warn 14 | Pass |
| Forced change | `su - ops1` after `chage -d 0` | prompted to change password | Pass |
| sudo allowed | `sudo -l -U ops1`, `sudo -l -U dev1` | `(ALL) ALL` | Pass |
| sudo denied | `sudo -l -U hr1` | not allowed | Pass |
| sudo is per host | `sudo whoami` as `ops1` on client | denied | Pass |
| sudo audit trail | `sudo journalctl -t sudo` | allowed and denied attempts logged | Pass |
| Setgid | `ls -ld /srv/dept/*` | `drwxrws---` | Pass |
| Inheritance | new file by `dev1` in `/srv/dept/ops` | group `ops` | Pass |
| umask (login shell) | `su - dev1 -c umask` | `0002` | Pass |
| umask (non-department user) | `umask` as `student` | `0022` | Pass |

### Setgid proof

The same user (`dev1`, primary group `dev`) created each file in `/srv/dept/ops`:

```
-rw-rw-r--. dev1 ops  c.txt    # setgid ON  -> directory group
-rw-rw-r--. dev1 dev  d.txt    # setgid OFF -> creator's primary group
-rw-rw-r--. dev1 ops  e.txt    # created with no manual umask, setgid ON
```

---

## Troubleshooting log

### 1. Weak passwords produced BAD PASSWORD warnings

- **Symptom:** `passwd dev1` printed `BAD PASSWORD: The password is shorter than 8 characters` but succeeded.
- **Cause:** The password quality module warns, but root is allowed to override it when setting another user's password. Ordinary users cannot.
- **Takeaway:** A warning is not an error. Lab passwords are weak on purpose; never reuse them anywhere.

### 2. visudo: chose "Quit and save" with a syntax error

- **Symptom:** After writing an invalid line (`%ops ALL=(ALL ALL`), `visudo` offered `(e)dit`, `e(x)it` or `(Q)uit and save (DANGER!)`. Choosing `Q` saved the broken file. Every `sudo` command then printed `syntax error`, and `ops1` lost its sudo rights.
- **Fix:** Re-opened the file with `visudo -f /etc/sudoers.d/ops`, restored `%ops ALL=(ALL) ALL`, then verified with `sudo -l -U ops1`.
- **Takeaway:** Always choose `e` (fix) or `x` (abort). `Q` bypasses the protection `visudo` exists to provide. A mistake in the main `/etc/sudoers` could lock out all administration, so rules live in separate files under `/etc/sudoers.d/`.

### 3. A test that did not test what it claimed

- **Symptom:** The first setgid test created `b.txt` with group `ops`, apparently proving the feature. But the file was owned by `ops1`, not `dev1`.
- **Cause:** The command used a comma instead of a semicolon:

  ```bash
  su - dev1 -c "umask 002 , touch /srv/dept/ops/b.txt"
  ```

  `touch` never ran. Later, `echo hi >> b.txt` run by `ops1` created the file, and its primary group is already `ops`, so setgid was never exercised.
- **Fix:** Re-ran the test with `;`, and added a control test (setgid removed) so both outcomes were visible (`c.txt` vs `d.txt`).
- **Takeaway:** A test must be able to fail. Check the **owner and group** in `ls -l`, not only the group, to confirm which user actually created a file.

### 4. "Permission denied" on `ls` as student

- **Symptom:** `ls -l /srv/dept/ops` failed for `student`.
- **Cause:** Expected behavior. The directory is `770 root:ops` and `student` is not a member, so `student` falls under "others" (no access). This confirms the directory is protected.
- **Takeaway:** Reading a file needs `x` on every directory in its path. A file can be world-readable and still unreachable.

### 5. Setgid does not fix existing files

- **Symptom:** `a.txt` stayed in group `dev` after setgid was enabled.
- **Fix:** `sudo chgrp ops /srv/dept/ops/a.txt`.
- **Takeaway:** Setgid affects only files created afterwards.

### 6. umask differed between `su` and `su -`

- **Symptom:** `su dev1 -c umask` returned `0022`, while `su - dev1 -c umask` returned `0002`.
- **Cause:** `su -` starts a login shell, which reads `/etc/profile` and `/etc/profile.d/*.sh`. Plain `su` starts a non-login shell, so the script is skipped.
- **Takeaway:** Verify login-time settings with a login shell, and know that non-login shells and services will not read them.

### 7. Wrong command substitution syntax

- **Symptom:** While creating the umask script on the client, the line `case $"id -Gn" in` was typed instead of `case " $(id -Gn) " in`. Cancelled with `Ctrl+C` before anything was written.
- **Cause:** In bash, `$"..."` is a locale-translated string. It does not run a command. Command substitution is `$(...)`.

### 8. Observations that were not errors

- `chage -l ops1` showed default values after the password change. The policy had only ever been applied to `dev1`; `-d 0` changes just the last-change date.
- On the client, `sudo whoami` was denied for every user, because the `sudoers` rule exists only on the server.

---

## Minor command-line slips

| Typed | Problem | Correct |
|-------|---------|---------|
| `whoim`, `exi` | Misspelled commands | `whoami`, `exit` |
| `usermod ops1 -aG dev` | Works, but options after the username are non-standard | `usermod -aG dev ops1` |
| `ls -l` on a protected directory | Needs privileges | `sudo ls -l` |

## Lessons learned

1. Group membership is privilege. Adding a user to a group also grants every right attached to that group (here, `sudo`).
2. `usermod -G` replaces; `usermod -aG` appends.
3. `chage` changes policy for existing users, `login.defs` only for new ones.
4. In `visudo`, choose `e` or `x`, never `Q` after an error.
5. Setgid sets the group of new files; umask sets their permissions. Shared directories need both.
6. Configuration is per host: users, groups, `sudoers` and umask scripts must be repeated on each machine.
7. Validate every test by looking at who created the file, not only at its group.

## RHCSA objectives practiced

- Create, modify and delete local users and groups; manage group membership
- Manage password aging with `chage`
- Configure `sudo` access with `visudo` and `/etc/sudoers.d/`
- List, set and change standard permissions, including special permissions (setgid)
- Create and configure setgid directories for collaboration
- Control default permissions with umask, and understand login shell configuration
- Use `journalctl` to review authentication events

## Security notes

- No passwords, password hashes or `/etc/shadow` content are stored in this repository.
- Lab passwords are intentionally simple and must never be reused.
- `gpgcheck=0` from stage 01 and the broad rule `%ops ALL=(ALL) ALL` are acceptable for an isolated lab only. In production, grant only the specific commands each team needs.

## Next stage

`03-storage`: partitions, LVM, file systems, `/etc/fstab` by UUID, swap, and growing a volume online.
