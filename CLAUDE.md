# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

This is an Ansible role for installing and configuring the Wazuh agent on Ubuntu/Debian systems. Wazuh is an open-source security monitoring platform.

## Development Commands

### Linting
```bash
yamllint .                    # Lint all YAML files
ansible-lint                  # Lint Ansible code (currently disabled in CI)
```

### Pre-commit Hooks
```bash
pre-commit install            # Install hooks
pre-commit run --all-files    # Run all hooks manually
```

### Tool Management
Uses `mise` for tool versions (Ansible 13, pipx 1.8). Run `mise install` to set up.

### Testing with Molecule
```bash
pip install -r requirements.txt   # Install molecule and dependencies
molecule test                     # Run full test suite
molecule converge                 # Apply role to test container
molecule verify                   # Run verification only
molecule login                    # Access container for debugging
molecule destroy                  # Clean up test containers
```

## Expected Role Structure

Standard Ansible role layout:
- `tasks/main.yml` - Entry point for role tasks
- `handlers/main.yml` - Service restart handlers
- `defaults/main.yml` - Default variables
- `vars/main.yml` - Role variables (if needed)
- `templates/` - Jinja2 templates (e.g., ossec.conf.j2)
- `files/` - Static files
- `meta/main.yml` - Role metadata (exists)

## Trivy Container Image Scanning

`wazuh_agent_trivy_enabled` (`auto`, `true` or `false`) decides whether the role installs Trivy and jq, `files/trivy_scan.sh` as `/var/ossec/wodles/trivy/trivy_scan.sh`, and the `trivy` command wodle in `templates/ossec.conf.j2`; `auto` means `/usr/bin/docker` or `/usr/bin/podman` exists. The script uses Docker when `docker info` works, otherwise rootful Podman when `/run/podman/podman.sock` exists, and otherwise exits 0 silently. Trivy writes each image export under `TMPDIR`, so the script sets it to `tmp` in the cache directory, a root-only directory the role creates on disk, and empties it on start and exit under an exclusive `flock` on the script itself, because `/tmp` can be a tmpfs smaller than an image and overlapping runs share the directory. The cache directory, which also holds Trivy's databases, is `wazuh_agent_trivy_cache_dir`, default `/var/cache/trivy`; the wodle passes it as the script's second argument only when it is not the default, so the default `ossec.conf` stays unchanged and a role bump does not restart the agent, which would start a scan. Because the role sets the directory to mode 0700 and the script empties its `tmp`, both refuse a path whose last component does not start with `trivy` or that is not plain and absolute, and a custom path that contains a symbolic link, meaning `realpath -m` changes its `tmp`; keep the two checks the same. The role leaves the owner and mode of an existing default `/var/cache/trivy` alone, and neither checks it for links, so a host that links it sees no change on a role bump. Accepted risks come from homelab-wazuh's `roles/wazuh/files/trivy-accepted-risks.yaml`, which Wazuh pushes to agents in the `homelab` and `default` groups as `/var/ossec/etc/shared/trivy-accepted-risks.json`; the script validates it with jq (one JSON value only, `reason` one of `false-positive`, `vendor-image` or `no-fix`) into `$TMPDIR/accepted-risks.json`, which jq reads per image because a single argument is capped at 128 KiB, writes each image name's matching entries (`images` globs, `*` only, anchored) to `$TMPDIR/accepted-risks.yaml` with `expired_at` as RFC 3339 midnight UTC, because Trivy rejects a quoted `YYYY-MM-DD`, and passes `--ignorefile`; an image ID is scanned once per distinct set of entries its running names match and reported under the first name with that set, so an entry never hides a finding from a name it does not cover; a missing, unreadable or invalid file means no ignores, never a failed scan. Each stdout line of the script is the `{"trivy":{...}}` object that homelab-wazuh rules 100200 to 100204 parse, so keep its fields unchanged. The wodle forwards stderr as well as stdout, so the script sends errors to syslog. Molecule has no container engine: converge creates a `/usr/bin/podman` stand-in so `auto` is exercised, and verify runs the script against stub `docker`, `podman` and `trivy` commands, a bare Podman socket, the fixture `molecule/default/files/trivy_report.json` and valid and invalid accepted-risk lists, and the trivy stub keeps a copy of each ignore file it is given and drops the IDs it lists, ignoring `expired_at`. verify also runs the script and the role with another cache directory, with invalid ones (`molecule/default/tasks/invalid_cache_dir.yml`) and with linked ones, and the script with the default directory as a link.

## auditd

README.md's System call auditing section describes the rules, keys and variables. In check mode on a host's first run the rules file, the stale-rules check and the service task are skipped, because the package is not installed and neither `/etc/audit/rules.d` nor the unit exists. The Molecule container has no kernel audit interface, so converge sets `wazuh_agent_auditd_start: false`, which skips starting auditd, the stale-rules check and the `Load audit rules` handler, so the rules are never loaded in CI. Converge creates the account `wazuh-ansible` (uid 1500) and lists it with a name the container lacks in `wazuh_agent_auditd_exclude_users`, standing in for the Ansible connection account; the role reads every account with one keyless `getent passwd` and renders the listed names' uids, because auditctl rejects an unknown name when it loads the rules. Verify then runs the role with the list empty and checks the two execve rules equal v1.7.0's, runs `augenrules` in place of the v1.7.0 handler, runs the role with a null entry and the account and checks only uid 1500 is excluded, checks `augenrules --check` reports the rules stale, creates 60 accounts and checks the role refuses to exclude them all, because auditctl accepts at most 63 fields in a rule, and ends by running the role again with `wazuh_agent_auditd_enabled: false` to check the opt-out removes the rules file.

## Agent registration

`agent-auth` takes `wazuh_registration_password` as `-P`, so the registration task has `no_log: true` and the display task prints only its rc, stdout and stderr, never the registered `cmd`. verify runs `ansible-playbook -vvvv` on `converge.yml` from the controller with `molecule/default/vars/registration.yml`, a dummy password and the manager address `127.0.0.1`, passed as a file because `-vvvv` prints the command's own arguments, and asserts the password is in neither stdout nor stderr while the failure message is shown.

## YAML Style

Line length max 120, truthy values must be "true"/"false"/"yes"/"no", 1 space minimum after comments.

## Commit Convention

Uses conventional commits with semantic-release. Prefixes: `feat:`, `fix:`, `docs:`, `refactor:`, `perf:`, `test:`, `ci:`, `chore:`.
