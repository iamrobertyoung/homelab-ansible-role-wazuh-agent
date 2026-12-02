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

`wazuh_agent_trivy_enabled` (`auto`, `true` or `false`) decides whether the role installs Trivy and jq, `files/trivy_scan.sh` as `/var/ossec/wodles/trivy/trivy_scan.sh`, and the `trivy` command wodle in `templates/ossec.conf.j2`; `auto` means `/usr/bin/docker` or `/usr/bin/podman` exists. The script uses Docker when `docker info` works, otherwise rootful Podman when `/run/podman/podman.sock` exists, and otherwise exits 0 silently. Trivy writes each image export under `TMPDIR`, so the script sets it to `/var/cache/trivy/tmp`, a root-only directory the role creates on disk, and empties it on start and exit under an exclusive `flock` on the script itself, because `/tmp` can be a tmpfs smaller than an image and overlapping runs share the directory. Each stdout line of the script is the `{"trivy":{...}}` object that homelab-wazuh rules 100200 to 100204 parse, so keep its fields unchanged. The wodle forwards stderr as well as stdout, so the script sends errors to syslog. Molecule has no container engine: converge creates a `/usr/bin/podman` stand-in so `auto` is exercised, and verify runs the script against stub `docker`, `podman` and `trivy` commands, a bare Podman socket and the fixture `molecule/default/files/trivy_report.json`.

## YAML Style

Line length max 120, truthy values must be "true"/"false"/"yes"/"no", 1 space minimum after comments.

## Commit Convention

Uses conventional commits with semantic-release. Prefixes: `feat:`, `fix:`, `docs:`, `refactor:`, `perf:`, `test:`, `ci:`, `chore:`.
