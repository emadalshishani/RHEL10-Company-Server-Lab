# 05-selinux-firewall-web: A Web Server on a Non-Standard Port with SELinux Enforcing

**Project:** RHEL 10 "company server" lab, built in stages to practice RHCSA (EX200) skills
**Stage:** 05 of the project, completed and verified after reboot
**Hosts:** `server.lab.local` (192.168.56.10, web server) and `client.lab.local` (192.168.56.11, test client), RHEL 10.1
**Depends on:** [01-base](../01-base/README.md) (network, names, local ISO repositories)

An Apache web server serves a page from a custom directory (`/srv/web`) on a non-standard port (TCP 8081). SELinux stays in **enforcing** mode and the firewall stays on. Two SELinux labels and one firewall rule have to be configured correctly before the client can load the page.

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

Three independent controls decide whether a request reaches the page:

| Layer | What it checks | Default result for this setup | Fix |
|-------|----------------|-------------------------------|-----|
| SELinux, port label | May `httpd_t` bind to TCP 8081? | Denied: 8081 is labeled `transproxy_port_t` | Label the port `http_port_t` |
| SELinux, file label | May `httpd_t` read `/srv/web`? | Denied: `/srv/web` is labeled `var_t` | Label it `httpd_sys_content_t` |
| Firewall | Is TCP 8081 open on the server? | Rejected | `firewall-cmd --add-port=8081/tcp` |

SELinux mode stayed **Enforcing** the whole time (`getenforce`). It was never disabled or set to permissive.

## Implementation

### 1. Install and create the site

```bash
getenforce                                              # Enforcing
sudo dnf --disablerepo='rhel-*' install -y httpd        # local ISO repos (see stage 04 for the GPG note)
sudo mkdir /srv/web
echo "Company intranet" | sudo tee /srv/web/index.html
```

`/etc/httpd/conf.d/intranet.conf`:

```apache
Listen 8081
<VirtualHost *:8081>
    DocumentRoot "/srv/web"
    <Directory "/srv/web">
        Require all granted
    </Directory>
</VirtualHost>
```

```bash
sudo httpd -t                       # Syntax OK
sudo systemctl enable --now httpd   # fails at first: see troubleshooting entry 1
```

### 2. Fix the port label

```bash
sudo semanage port -l | grep -w 8081                      # transproxy_port_t tcp 8081
sudo semanage port -a -t http_port_t -p tcp 8081          # "already defined, modifying instead"
sudo semanage port -l -C                                  # only local changes: http_port_t tcp 8081
sudo systemctl restart httpd
```

`semanage port` writes to the policy store, so the rule is permanent.

### 3. Fix the file label

```bash
sudo semanage fcontext -a -t httpd_sys_content_t '/srv/web(/.*)?'
sudo restorecon -Rv /srv/web
ls -dZ /srv/web /srv/web/index.html          # httpd_sys_content_t
curl http://localhost:8081
```

`semanage fcontext` saves a rule in the policy. `restorecon` applies the saved rules to the existing files. Together they survive a relabel, unlike `chcon`.

### 4. Open the firewall (server)

```bash
sudo firewall-cmd --permanent --add-port=8081/tcp
sudo firewall-cmd --reload
sudo firewall-cmd --list-ports                # 8081/tcp
```

From the client:

```bash
curl http://server:8081                       # Company intranet
```

## Verification

Server-side checks were repeated after `sudo reboot`. The client request was verified before the reboot.

| Check | Command | Expected | Result |
|-------|---------|----------|--------|
| SELinux mode | `getenforce` | `Enforcing` | Pass |
| Service | `systemctl is-active httpd` | `active` | Pass |
| Page on the server | `curl http://localhost:8081` | page text | Pass |
| Port rule | `sudo semanage port -l -C` | `http_port_t tcp 8081` | Pass |
| File labels | `ls -dZ /srv/web /srv/web/index.html` | `httpd_sys_content_t` | Pass |
| Firewall | `sudo firewall-cmd --list-ports` | `8081/tcp` | Pass |
| From the client | `curl http://server:8081` | page text | Pass (before reboot) |

---

## Troubleshooting log

### 1. httpd would not start

- **Symptom:** `systemctl enable --now httpd` failed. The log showed `(13)Permission denied: AH00072: make_sock: could not bind` for port 8081.
- **Diagnosis:** Error 13 as root points to SELinux. `sudo ausearch -m avc -ts recent` showed:

  ```
  denied { name_bind } ... comm="httpd" src=8081
  scontext=...httpd_t... tcontext=...transproxy_port_t... tclass=tcp_socket permissive=0
  ```

  `httpd_t` tried to bind a port labeled `transproxy_port_t`. Two denials appeared because Apache binds one IPv4 and one IPv6 socket.
- **Fix:** Label the port `http_port_t` (section 2).
- **Takeaway:** Port 8081 was **not** unlabeled: it already had a label. `semanage port -a` on a labeled port may refuse on some versions (the fix is then `-m`). On this system it printed `already defined, modifying instead` and applied the change.

### 2. 403 Forbidden, and the Red Hat test page

- **Symptom:** After the port fix, `curl -i` returned `HTTP/1.1 403 Forbidden` and a long HTML page titled "Test Page for the HTTP Server".
- **Cause A:** `/srv/web` and `index.html` were labeled `var_t`. The AVC was `denied { getattr } ... path="/srv/web/index.html" ... tcontext=...var_t... tclass=file`.
- **Cause B of the confusing body:** `/etc/httpd/conf.d/welcome.conf` shows the default test page for a 403 error, so the page body was not the site's content.
- **Fix:** `semanage fcontext` plus `restorecon` (section 3). The status changed from `403` to `200`.
- **Takeaway:** Read the HTTP status, not the body. Use `curl -s -o /dev/null -w '%{http_code}\n' URL` for a short result.

### 3. Firewall rule added on the wrong host

- **Symptom:** The client could not connect (`Failed to connect ... Could not connect to server`) even after a firewall change.
- **Cause:** The rule was added on the **client** instead of the **server**. The immediate failure (no long timeout) shows the server actively rejected the connection.
- **Fix:** Add the rule on the server, then remove the mistaken rule from the client (next entry).
- **Takeaway:** Check the host name in the prompt before running a command, especially when switching between machines.

### 4. firewalld runtime versus permanent configuration

- **Symptom:** After `firewall-cmd --remove-port=8081/tcp` and a reload on the client, the port was listed again. After `--permanent --remove-port=...`, it was still listed until a reload.
- **Cause:** `firewalld` has two configurations. Without `--permanent`, a change affects only the running firewall, and a reload loads the saved one. With `--permanent`, a change is saved but becomes active only after `--reload`.
- **Fix:** `--permanent` followed by `--reload`, then `--list-ports`.

### 5. Smaller observations

- `firewall-cmd --list-ports` as a normal user returned `Authorization failed ... polkit`. It needs `sudo`.
- `journalctl -xeu httpd.service` opens a pager (`q` to leave). Use `--no-pager` for plain output.
- `Referenced but unset environment variable ... OPTIONS` in the `httpd` log is harmless.

---

## Minor command-line slips

| Typed | Problem | Correct |
|-------|---------|---------|
| `autosearch` | Misspelled | `ausearch` |
| `Company internet` | Typo in the page text (cosmetic) | `Company intranet` |
| `--list-p` | Incomplete option (Tab completion offers `--list-ports` or `--list-protocols`) | `--list-ports` |

## Lessons learned

1. SELinux has independent labels for ports and for files. A service can fail twice, for two different reasons.
2. Read the AVC message: the action (`name_bind`, `getattr`), the process type (`scontext`) and the target label (`tcontext`) tell you what to change.
3. A custom port needs `semanage port`; a custom directory needs `semanage fcontext` followed by `restorecon`. `chcon` changes are temporary.
4. Never disable SELinux to make something work.
5. Check the HTTP status code, not the page body.
6. `firewall-cmd` has runtime and permanent modes. Use `--permanent` then `--reload`, and verify with `--list-ports`.
7. A rule belongs on the machine that provides the service.

## RHCSA objectives practiced

- Set enforcing and permissive modes for SELinux and keep it enforcing
- List and identify SELinux file and process contexts
- Restore default file contexts with `restorecon`
- Manage SELinux port labels with `semanage port`
- Diagnose and address routine SELinux policy violations
- Configure firewall settings with `firewall-cmd`
- Start and enable a service with `systemctl`

## Security notes

- SELinux was never disabled. Both problems were solved by labeling the right things.
- The port is open only on the server, and only for TCP 8081. The mistaken rule on the client was removed.
- `Require all granted` applies only to `/srv/web`, not to the whole file system.
- No credentials appear in this repository.

## Next stage

`06-operations`: scheduled jobs with `cron` and `at`, `systemd` timers, time synchronization with `chrony`, and persistent journal logs.
