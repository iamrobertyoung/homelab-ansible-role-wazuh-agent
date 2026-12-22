# homelab-ansible-role-wazuh-agent

[![Lint](https://github.com/iamrobertyoung/homelab-ansible-role-wazuh-agent/actions/workflows/lint.yml/badge.svg)](https://github.com/iamrobertyoung/homelab-ansible-role-wazuh-agent/actions/workflows/lint.yml)
[![Release](https://github.com/iamrobertyoung/homelab-ansible-role-wazuh-agent/actions/workflows/release.yml/badge.svg)](https://github.com/iamrobertyoung/homelab-ansible-role-wazuh-agent/actions/workflows/release.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://opensource.org/licenses/MIT)

Ansible role for installing and configuring the Wazuh agent on Debian/Ubuntu systems.

## Requirements

- Ansible >= 2.15
- Target: Ubuntu (focal, jammy, noble) or Debian (bullseye, bookworm)

## Role Variables

| Variable | Default | Description |
|----------|---------|-------------|
| `wazuh_manager_address` | `wazuh.local.iamrobertyoung.co.uk` | Wazuh manager address |
| `wazuh_manager_port` | `1514` | Wazuh manager port |
| `wazuh_agent_group` | `homelab` | Agent group for centralized configuration |
| `wazuh_agent_name` | `{{ inventory_hostname }}` | Agent name to register with manager |
| `wazuh_registration_password` | `""` | Registration password (if the manager requires one), kept out of Ansible output |
| `wazuh_repo_key_url` | `https://packages.wazuh.com/key/GPG-KEY-WAZUH` | Wazuh GPG key URL |
| `wazuh_repo_url` | `https://packages.wazuh.com/4.x/apt/` | Wazuh APT repository URL |
| `wazuh_agent_trivy_enabled` | `auto` | Trivy container image scanning: `auto` turns it on where `/usr/bin/docker` or `/usr/bin/podman` exists, `true` or `false` forces it |
| `wazuh_agent_trivy_cache_dir` | `/var/cache/trivy` | Directory for Trivy's databases and, in its `tmp`, the temporary image exports; the last component must start with `trivy` (see [Cache directory](#cache-directory)) |
| `wazuh_agent_auditd_enabled` | `true` | Install auditd, its Wazuh rules and the `audit.log` localfile; `false` opts a host out and removes the role's rules file |
| `wazuh_agent_auditd_exclude_users` | `[ansible_user]` when it is defined, otherwise `[]` | Accounts whose commands the default `execve` rules do not record, rendered as their user IDs; `[]` records every account's commands, as v1.7.0 did |
| `wazuh_agent_auditd_rules` | see `defaults/main.yml` | Audit rules written to `/etc/audit/rules.d/wazuh.rules`; set it to replace the defaults |
| `wazuh_agent_auditd_start` | `true` | Start auditd and load the rules; `false` only installs and enables it, without the package starting it, for a container without the kernel audit interface |

## Usage

### Install via requirements.yml

```yaml
- src: git@github.com:iamrobertyoung/homelab-ansible-role-wazuh-agent.git
  scm: git
  version: main
  name: wazuh_agent
```

```bash
ansible-galaxy install -r requirements.yml
```

### Example Playbook

```yaml
- hosts: servers
  become: true
  roles:
    - role: wazuh_agent
```

### Override defaults

```yaml
- hosts: servers
  become: true
  roles:
    - role: wazuh_agent
      vars:
        wazuh_manager_address: wazuh.example.com
        wazuh_agent_group: production
```

## What Gets Installed

- Wazuh APT repository and GPG key
- Wazuh agent package
- Agent configuration (`/var/ossec/etc/ossec.conf`)
- Agent service enabled and started
- Unless `wazuh_agent_auditd_enabled` is `false`: the `auditd` package, the rules file `/etc/audit/rules.d/wazuh.rules`, loaded with `augenrules --load`, `/root/.ssh` (mode `0700`) if it is missing and the rules watch it, auditd enabled and started, and an `audit` localfile for `/var/log/audit/audit.log` in `ossec.conf`
- On hosts with Trivy scanning enabled: Aqua Security's Trivy APT repository and key, the `trivy` and `jq` packages, the scan script `/var/ossec/wodles/trivy/trivy_scan.sh`, its root-only temporary directory `tmp` in `wazuh_agent_trivy_cache_dir` (`/var/cache/trivy/tmp` by default) and a command wodle in `ossec.conf`

## System call auditing

By default the role installs auditd and writes `/etc/audit/rules.d/wazuh.rules`, which `augenrules --load` merges with the package's own rules into `/etc/audit/audit.rules`, and the agent reads `/var/log/audit/audit.log` with `log_format` `audit`. Every rule carries one of the keys the Wazuh manager's stock CDB list `etc/lists/audit-keys` maps, so the manager's built-in audit rules alert on them with no manager change: `audit-wazuh-c` (command, rule 80792), `audit-wazuh-r` (read, 80783 to 80785), `audit-wazuh-w` (write, 80780 to 80782, with 80790 and 80791 for creates and deletes) and `audit-wazuh-a` (attribute change, 80786 to 80788). A watch carries one permission per rule, so each key matches what was done.

The default rules are:

- `execve` for both `arch=b64` and `arch=b32`, keyed `audit-wazuh-c`, except for the accounts in `wazuh_agent_auditd_exclude_users`.
- Reads of `/etc/shadow`, keyed `audit-wazuh-r`.
- Writes and attribute changes to `/etc/shadow`, `/etc/sudoers`, `/etc/sudoers.d`, `/etc/ssh` (which holds `sshd_config`, `sshd_config.d` and the host keys) and `/root/.ssh` (which holds root's `authorized_keys`). A directory watch covers the files inside it only if the directory exists when the rules load, so the role creates `/root/.ssh` with mode `0700` when it is missing and leaves an existing one unchanged.

Ahead of every rule, the file excludes the `execve` of `/var/ossec/bin/agent-auth` with `-A never,exit` rules, because the role passes the registration password to it as `-P` and an `execve` record keeps the command line. `-A` puts them at the head of the kernel's exit list, where the first matching rule decides, so no `execve` rule in any `rules.d` file records it.

The `execve` and `/etc/shadow` read rules carry the filters `auid>=1000 -F auid!=unset` from Wazuh's documentation, which skip processes with no login session behind them: system services, containers started by Docker or Podman, which keeps the volume reasonable on container hosts, and anything run before a login sets its audit user ID. The filters also skip root's own login sessions (audit user ID 0) and root's cron jobs; commands a user runs with `sudo` keep that user's audit user ID and are recorded. The write and attribute watches have no filter, so they record every change whoever makes it.

The `execve` rules also skip the accounts listed in `wazuh_agent_auditd_exclude_users`, which defaults to the account Ansible connects as (`ansible_user`), because every task of a run, `become` ones included, keeps that login's audit user ID and would raise an `Audit: Command` alert (rule 80792) each. The role reads the host's accounts with `getent passwd` and adds `-F auid!=<user ID>` for each listed name to both `execve` rules only; it renders the number because `auditctl` resolves a name in an `auid` field when the rules load and rejects the rule if the name is unknown, which would stop every later rule loading. A name the host does not have, or does not list because account enumeration is off, and a null entry, are left out. `auditctl` accepts at most 63 fields in a rule, its key included, and each default `execve` rule already uses four, so the role fails before writing the rules when the listed accounts have more than 59 distinct user IDs, or when any rule in `wazuh_agent_auditd_rules` has more than 63 fields. The trade-off: commands run by an excluded account, whether by Ansible or by someone misusing that account's key, are no longer recorded, while its reads of `/etc/shadow` and every change to `/etc/shadow`, `/etc/sudoers`, `/etc/sudoers.d`, `/etc/ssh` and `/root/.ssh` still alert. Set the list to `[]` to record every account's commands, which renders the v1.7.0 rules exactly. When the login comes from `remote_user` or the SSH configuration rather than `ansible_user`, the default is empty, so set the list to that account by name. The exclusion is part of the default `execve` rules, so a replacement `wazuh_agent_auditd_rules` excludes no one unless its own rules carry `-F auid!=` fields.

Set `wazuh_agent_auditd_rules` to replace the defaults; the `agent-auth` exclusion stays ahead of them. `auditctl -R` stops at the first rule it cannot load, so a bad rule leaves every later rule unloaded and fails the role's handler; Wazuh alerts only on the keys in `etc/lists/audit-keys` unless the manager's list gains more.

The role leaves auditd's failure and disk actions non-fatal. The rules file sets failure mode `-f 1`, which logs an audit failure to the kernel log, and since `augenrules` keeps only the last `-f` it finds and `wazuh.rules` sorts after the package's `audit.rules`, that is the mode loaded. The role does not change `/etc/audit/auditd.conf`, whose Debian and Ubuntu defaults are `space_left_action = SYSLOG` and `SUSPEND` for `admin_space_left_action`, `disk_full_action` and `disk_error_action`, so a full or failing disk stops audit logging instead of halting the host.

The role loads the rules whenever `/etc/audit/rules.d/wazuh.rules` changes, and also when `augenrules --check` reports that `rules.d` no longer matches `/etc/audit/audit.rules`, such as after a run that failed before its handler. That check compares files, so a rule the kernel refused to load is not detected until the file changes again.

Turning it off (`wazuh_agent_auditd_enabled: false`) removes the localfile from `ossec.conf` and `/etc/audit/rules.d/wazuh.rules`, then reloads the remaining rules with `augenrules --load` when `wazuh_agent_auditd_start` is `true`. The role leaves the `auditd` package, the running service and any other rules on the host; run `apt-get purge auditd` if nothing else on the host uses it.

After a release reaches a host, log in as a user with a user ID of 1000 or more who is not in `wazuh_agent_auditd_exclude_users`, run a command and `sudo cat /etc/shadow > /dev/null`, then check the Wazuh dashboard for that agent's `Audit: Command` alerts (rule 80792) naming the command and `sudo`, and an `Audit: Watch - Read access: /etc/shadow` alert (rule 80784). `sudo ausearch -k audit-wazuh-c -i` on the host shows the raw events.

## Container image scanning

Where Trivy scanning is enabled, the agent's own `ossec.conf` runs `/var/ossec/wodles/trivy/trivy_scan.sh <inventory host name>`, followed by the cache directory when it is not the default, on start and every 3 days, with a 4 hour timeout, after which Wazuh stops the whole script with SIGTERM. The clock starts before the containers are listed, so it covers three scans that each run to Trivy's 60 minute limit; four scans finish only if some take well under an hour, since four full-hour scans plus listing and start-up exceed it. Remote commands stay off, because the wodle is in the agent's local configuration rather than the manager's centralised `agent.conf`.

The script scans the image of each running container by its image ID (from `docker ps` and `docker inspect`, deduplicated unless the names it runs under have different accepted risks, described below) with `trivy image --image-src docker --scanners vuln --severity HIGH,CRITICAL --ignore-unfixed`, allowing each image 60 minutes, since copying a multi-GB image out of the engine can take most of 15, and prints one JSON line per Critical or High finding that has a fixed version. Where Docker is not usable but the rootful Podman socket `/run/podman/podman.sock` exists, it lists the running rootful containers with `podman ps` and `podman inspect` instead and scans with `--image-src podman --podman-host /run/podman/podman.sock` and otherwise the same flags. Rootless Podman containers are not scanned, the role does not enable `podman.socket`, and Trivy marks its Podman image source experimental. Each finding is printed as:

```json
{"trivy":{"source":"host","host":"<inventory host name>","image":"<image>","vulnerability_id":"CVE-...","pkg_name":"...","installed_version":"...","fixed_version":"...","severity":"CRITICAL","title":"...","primary_url":"..."}}
```

The Wazuh manager decodes these lines with its built-in JSON decoder and alerts on them with the `trivy` rules in homelab-wazuh. Nothing else may be printed to stdout or stderr, since the wodle forwards both, so the script logs errors to syslog with the tag `trivy-scan` and exits 1 when any image failed to scan, which the agent records in `/var/ossec/logs/ossec.log`. If listing the running containers fails it logs that and exits 1. Without a usable Docker CLI and daemon, or the podman CLI and its rootful socket, it prints nothing and exits 0. Trivy keeps its vulnerability databases in `wazuh_agent_trivy_cache_dir`, `/var/cache/trivy` by default: the vulnerability database alone is about 1.7 GB on disk, and Trivy adds its Java database there too when an image contains Java archives. Trivy copies each image out of Docker or Podman into a temporary file before scanning it, so the script points `TMPDIR` at that directory's `tmp` on disk rather than `/tmp`, which on some hosts is a tmpfs smaller than the largest image; that filesystem needs free space of about the largest running image's size on top of the databases. The script empties `tmp`, never the databases, when it starts, even without a usable container engine, and when it exits, so exports a killed or interrupted run left behind do not accumulate, and it recreates `tmp` if the cache was cleared. Only one run at a time uses it: each run takes an exclusive `flock` on the script file itself, and a run that finds it held logs that to syslog and exits 0.

Accepted risks are not reported. The list lives in homelab-wazuh as `roles/wazuh/files/trivy-accepted-risks.yaml`, where each entry names a Trivy vulnerability `id`, the `images` it applies to as globs where `*` matches any run of characters, a `reason` (`false-positive`, `vendor-image` or `no-fix`), a `statement` and an `expired_at` review-by date (`YYYY-MM-DD`). The manager publishes it as JSON in the `homelab` and `default` agent group folders, and Wazuh's centralized configuration copies it to each agent in those groups as `/var/ossec/etc/shared/trivy-accepted-risks.json`; an agent in any other group gets no list. For each image the script writes the entries whose globs match the whole image name it reports (`.Config.Image`, such as `traefik:v3.6`; Podman reports fully qualified names such as `docker.io/library/traefik:v3.6`, which `traefik:*` does not match) to Trivy's ignore file `accepted-risks.yaml` in the cache directory's `tmp` and passes it with `--ignorefile`. An image ID that runs under several names is scanned once for each distinct set of entries those names match and reported under the first name with that set, so an entry for `nginx:1` does not hide a finding from a container running the same image as `nginx:latest`: that finding is reported under `nginx:latest`, and a finding no entry covers is reported under both names. Trivy then drops those findings until 00:00 UTC on the `expired_at` date, after which it reports them again. Without the file the script scans with no ignores, and if the file cannot be read, holds anything besides the one list, or any entry is malformed (a missing field, a `reason` other than those three, an empty `images` list or an invalid date) it logs that to syslog and scans with no ignores, because Trivy would otherwise fail the whole image on an entry it cannot parse.

### Cache directory

Set `wazuh_agent_trivy_cache_dir` to keep the databases and image exports on another filesystem, for example `/srv/trivy`. Every scan empties its `tmp`, so use a directory nothing else uses. The role makes a custom cache directory, the `tmp` of any cache directory and any missing parent it creates owned by root with mode `0700`. It leaves the owner and mode of an existing default `/var/cache/trivy` alone. The role, before it changes anything, and the script, before it creates or deletes anything, both refuse a value that is not an absolute path of letters, digits, dots, underscores and hyphens, has a component starting with `.` or `-` (`..` included), ends in `/`, or whose last component does not start with `trivy`. That rules out an empty value, `/`, `/var` and any shared directory such as `/opt`. Both also refuse a custom directory when any part of its path, or its `tmp`, is a symbolic link, so give the real path. A default `/var/cache/trivy` that is a link is not checked and keeps working as before.

Changing the directory restarts the agent, which starts a scan, and that first scan downloads the databases again. The role leaves the old directory, such as `/var/cache/trivy`, in place; delete it to free its space.

Turning scanning off (`wazuh_agent_trivy_enabled: false`, or `auto` on a host with neither Docker nor Podman) only removes the wodle from `ossec.conf`. The role leaves the Trivy APT source `/etc/apt/sources.list.d/trivy.list` and its key `/etc/apt/keyrings/trivy.asc`, the `trivy` and `jq` packages, the script directory `/var/ossec/wodles/trivy` and the cache directory `wazuh_agent_trivy_cache_dir`, which holds the temporary directory `tmp`, on the host. To remove them, run `apt-get purge trivy` (and `jq` if nothing else on the host uses it), delete those four paths, then run `apt-get update`.

## License

MIT
