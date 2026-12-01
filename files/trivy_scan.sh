#!/usr/bin/env bash
# Each stdout line must stay exactly the {"trivy":{...}} object that homelab-wazuh rules 100200 to 100204 decode.
set -uo pipefail

# The command wodle sends stderr to the manager along with stdout, so errors go to syslog instead.
exec 2> >(exec logger -t trivy-scan >/dev/null 2>&1)

host="${1:?usage: trivy_scan.sh <inventory host name>}"

command -v docker >/dev/null && docker info >/dev/null 2>&1 || exit 0

# Scanning by image ID, not tag, means a tag re-pulled during the run cannot swap in an image that is not running.
if ! containers=$(docker ps -q | xargs -r docker inspect --format '{{.Image}} {{.Config.Image}}'); then
  echo "listing running containers failed" >&2
  exit 1
fi

filter='.Results[]?.Vulnerabilities[]?
  | {trivy: {
      source: "host",
      host: $host,
      image: $image,
      vulnerability_id: (.VulnerabilityID // ""),
      pkg_name: (.PkgName // ""),
      installed_version: (.InstalledVersion // ""),
      fixed_version: (.FixedVersion // ""),
      severity: (.Severity // ""),
      title: (.Title // ""),
      primary_url: (.PrimaryURL // "")
    }}'

failed=0
while read -r id image; do
  if ! trivy image --image-src docker --scanners vuln --severity HIGH,CRITICAL --ignore-unfixed --format json \
    --quiet --cache-dir /var/cache/trivy --timeout 15m "$id" </dev/null |
    jq -c --arg host "$host" --arg image "$image" "$filter"; then
    echo "scan of $image ($id) failed" >&2
    failed=1
  fi
done < <(awk 'NF && !seen[$1]++' <<<"$containers")

exit "$failed"
