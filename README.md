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
| `wazuh_registration_password` | `""` | Registration password (if manager requires it) |
| `wazuh_repo_key_url` | `https://packages.wazuh.com/key/GPG-KEY-WAZUH` | Wazuh GPG key URL |
| `wazuh_repo_url` | `https://packages.wazuh.com/4.x/apt/` | Wazuh APT repository URL |
| `wazuh_agent_trivy_enabled` | `auto` | Trivy container image scanning: `auto` turns it on where `/usr/bin/docker` or `/usr/bin/podman` exists, `true` or `false` forces it |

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
- On hosts with Trivy scanning enabled: Aqua Security's Trivy APT repository and key, the `trivy` and `jq` packages, the scan script `/var/ossec/wodles/trivy/trivy_scan.sh`, its root-only temporary directory `/var/cache/trivy/tmp` and a command wodle in `ossec.conf`

## Container image scanning

Where Trivy scanning is enabled, the agent's own `ossec.conf` runs `/var/ossec/wodles/trivy/trivy_scan.sh <inventory host name>` on start and every 3 days, with a 4 hour timeout, after which Wazuh stops the whole script with SIGTERM. The clock starts before the containers are listed, so it covers three scans that each run to Trivy's 60 minute limit; four scans finish only if some take well under an hour, since four full-hour scans plus listing and start-up exceed it. Remote commands stay off, because the wodle is in the agent's local configuration rather than the manager's centralised `agent.conf`.

The script scans the image of each running container by its image ID (from `docker ps` and `docker inspect`, deduplicated unless the names it runs under have different accepted risks, described below) with `trivy image --image-src docker --scanners vuln --severity HIGH,CRITICAL --ignore-unfixed`, allowing each image 60 minutes, since copying a multi-GB image out of the engine can take most of 15, and prints one JSON line per Critical or High finding that has a fixed version. Where Docker is not usable but the rootful Podman socket `/run/podman/podman.sock` exists, it lists the running rootful containers with `podman ps` and `podman inspect` instead and scans with `--image-src podman --podman-host /run/podman/podman.sock` and otherwise the same flags. Rootless Podman containers are not scanned, the role does not enable `podman.socket`, and Trivy marks its Podman image source experimental. Each finding is printed as:

```json
{"trivy":{"source":"host","host":"<inventory host name>","image":"<image>","vulnerability_id":"CVE-...","pkg_name":"...","installed_version":"...","fixed_version":"...","severity":"CRITICAL","title":"...","primary_url":"..."}}
```

The Wazuh manager decodes these lines with its built-in JSON decoder and alerts on them with the `trivy` rules in homelab-wazuh. Nothing else may be printed to stdout or stderr, since the wodle forwards both, so the script logs errors to syslog with the tag `trivy-scan` and exits 1 when any image failed to scan, which the agent records in `/var/ossec/logs/ossec.log`. If listing the running containers fails it logs that and exits 1. Without a usable Docker CLI and daemon, or the podman CLI and its rootful socket, it prints nothing and exits 0. Trivy keeps its vulnerability databases in `/var/cache/trivy`: the vulnerability database alone is about 1.7 GB on disk, and Trivy adds its Java database there too when an image contains Java archives. Trivy copies each image out of Docker or Podman into a temporary file before scanning it, so the script points `TMPDIR` at `/var/cache/trivy/tmp` on disk rather than `/tmp`, which on some hosts is a tmpfs smaller than the largest image; that filesystem needs free space of about the largest running image's size on top of the databases. The script empties that directory when it starts, even without a usable container engine, and when it exits, so exports a killed or interrupted run left behind do not accumulate, and it recreates the directory if the cache was cleared. Only one run at a time uses it: each run takes an exclusive `flock` on the script file itself, and a run that finds it held logs that to syslog and exits 0.

Accepted risks are not reported. The list lives in homelab-wazuh as `roles/wazuh/files/trivy-accepted-risks.yaml`, where each entry names a Trivy vulnerability `id`, the `images` it applies to as globs where `*` matches any run of characters, a `reason` (`false-positive`, `vendor-image` or `no-fix`), a `statement` and an `expired_at` review-by date (`YYYY-MM-DD`). The manager publishes it as JSON in the `homelab` and `default` agent group folders, and Wazuh's centralized configuration copies it to each agent in those groups as `/var/ossec/etc/shared/trivy-accepted-risks.json`; an agent in any other group gets no list. For each image the script writes the entries whose globs match the whole image name it reports (`.Config.Image`, such as `traefik:v3.6`; Podman reports fully qualified names such as `docker.io/library/traefik:v3.6`, which `traefik:*` does not match) to Trivy's ignore file `/var/cache/trivy/tmp/accepted-risks.yaml` and passes it with `--ignorefile`. An image ID that runs under several names is scanned once for each distinct set of entries those names match and reported under the first name with that set, so an entry for `nginx:1` does not hide a finding from a container running the same image as `nginx:latest`: that finding is reported under `nginx:latest`, and a finding no entry covers is reported under both names. Trivy then drops those findings until 00:00 UTC on the `expired_at` date, after which it reports them again. Without the file the script scans with no ignores, and if the file cannot be read, holds anything besides the one list, or any entry is malformed (a missing field, a `reason` other than those three, an empty `images` list or an invalid date) it logs that to syslog and scans with no ignores, because Trivy would otherwise fail the whole image on an entry it cannot parse.

Turning scanning off (`wazuh_agent_trivy_enabled: false`, or `auto` on a host with neither Docker nor Podman) only removes the wodle from `ossec.conf`. The role leaves the Trivy APT source `/etc/apt/sources.list.d/trivy.list` and its key `/etc/apt/keyrings/trivy.asc`, the `trivy` and `jq` packages, the script directory `/var/ossec/wodles/trivy` and the cache `/var/cache/trivy`, which holds the temporary directory `/var/cache/trivy/tmp`, on the host. To remove them, run `apt-get purge trivy` (and `jq` if nothing else on the host uses it), delete those four paths, then run `apt-get update`.

## License

MIT
