#!/usr/bin/env bash
# Each stdout line must stay exactly the {"trivy":{...}} object that homelab-wazuh rules 100200 to 100204 decode.
set -uo pipefail

# The command wodle sends stderr to the manager along with stdout, so errors go to syslog instead.
exec 2> >(exec logger -t trivy-scan >/dev/null 2>&1)

host="${1:?usage: trivy_scan.sh <inventory host name> [<Trivy cache directory>]}"
cache_dir=${2-/var/cache/trivy}

# $cache_dir/tmp is emptied below, so refuse what the role refuses, or a path or link could empty a shared directory.
# Links in the default path are allowed because releases before the directory was configurable followed them.
dedicated='^(/[A-Za-z0-9_][A-Za-z0-9._-]*)*/trivy[A-Za-z0-9._-]*$'
if [[ ! $cache_dir =~ $dedicated ||
  ($cache_dir != /var/cache/trivy && $(realpath -m -- "$cache_dir/tmp") != "$cache_dir/tmp") ]]; then
  echo "refusing Trivy cache directory '$cache_dir'" >&2
  exit 1
fi

# Overlapping runs share $scratch, so only one runs at a time. The lock is on this root-owned script, which sits outside
# the tree being emptied, rather than in world-writable /run/lock where any local user could hold it.
exec 9<"$0"
if ! flock -n 9; then
  echo "another trivy_scan.sh run holds the lock, skipping this run" >&2
  exit 0
fi

# Trivy writes each image export under $TMPDIR (Go's os.TempDir), and /tmp can be a tmpfs smaller than the image.
scratch=$cache_dir/tmp
# A run the wodle timeout kills or a power cut interrupts leaves exports that on disk no longer go away on reboot,
# so they are removed even when no container engine is usable.
clean_scratch() { find "$scratch" -mindepth 1 -delete; }
if [[ -d $scratch ]]; then
  clean_scratch
fi

podman_socket=/run/podman/podman.sock
if command -v docker >/dev/null && docker info >/dev/null 2>&1; then
  runtime=(docker)
  image_src=(--image-src docker)
# Only rootful Podman: wazuh-modulesd runs the wodle as root, and rootless instances each have their own socket.
elif command -v podman >/dev/null && [[ -S $podman_socket ]]; then
  runtime=(podman --url "unix://$podman_socket")
  image_src=(--image-src podman --podman-host "$podman_socket")
else
  exit 0
fi

# The directory is gone if someone cleared the Trivy cache since the role last ran.
install -d -m 0700 -- "$scratch" || exit 1
trap clean_scratch EXIT

# Scanning by image ID, not tag, means a tag re-pulled during the run cannot swap in an image that is not running.
if ! containers=$("${runtime[@]}" ps -q | xargs -r "${runtime[@]}" inspect --format '{{.Image}} {{.Config.Image}}'); then
  echo "listing running containers failed" >&2
  exit 1
fi

# Wazuh pushes this from the manager's agent group folder; the list itself lives in homelab-wazuh.
accepted_risks=/var/ossec/etc/shared/trivy-accepted-risks.json
# Trivy fails the whole image on an ignore entry it cannot parse, so every entry is checked here first.
valid_risks='if length == 1 then .[0].vulnerabilities else false end
  | if type == "array" and all(.[];
      (.id | type) == "string" and (.statement | type) == "string"
      and (.reason | IN("false-positive", "vendor-image", "no-fix"))
      and (.images | type) == "array" and (.images | length) > 0 and all(.images[]; type == "string")
      and (.expired_at | type) == "string"
      and ((.expired_at + "T00:00:00Z") as $t | try (($t | fromdate | todate) == $t) catch false))
    then . else false end'
# The list is read from a file per image because the kernel caps a single argument at 128 KiB.
accepted=$scratch/accepted-risks.json
if [[ ! -e $accepted_risks ]]; then
  echo '[]' >"$accepted"
elif ! jq -sce "$valid_risks" "$accepted_risks" >"$accepted"; then
  echo "$accepted_risks is unreadable or invalid, scanning without accepted risks" >&2
  echo '[]' >"$accepted"
fi

# Trivy has no per-image ignores, so each image gets its own file. Trivy picks the parser by extension and JSON is YAML.
# Trivy reads a quoted expired_at only as RFC 3339, so the date becomes midnight UTC.
ignorefile=$scratch/accepted-risks.yaml
image_risks='{vulnerabilities: [.[]
  | select(any(.images[];
      ("\\A" + (split("*") | map(gsub("(?<c>[.+?^$|()\\[\\]{}\\\\])"; "\\\(.c)")) | join(".*")) + "\\z") as $re
      | $image | test($re)))
  | {id, statement, expired_at: (.expired_at + "T00:00:00Z")}]}'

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

# One image ID can run under several names whose accepted risks differ. It is scanned once per distinct set and reported
# under the first name with that set, so an entry for one name never hides a finding from a name it does not cover.
declare -A scanned
failed=0
while read -r id image; do
  if ! risks=$(jq -c --arg image "$image" "$image_risks" "$accepted"); then
    echo "matching accepted risks to $image ($id) failed" >&2
    failed=1
    continue
  fi
  [[ -z ${scanned["$id $risks"]:-} ]] || continue
  scanned["$id $risks"]=1
  if ! printf '%s\n' "$risks" >"$ignorefile" ||
    ! TMPDIR=$scratch trivy image "${image_src[@]}" --scanners vuln --severity HIGH,CRITICAL --ignore-unfixed --format json \
      --quiet --cache-dir "$cache_dir" --timeout 60m --ignorefile "$ignorefile" "$id" </dev/null |
    jq -c --arg host "$host" --arg image "$image" "$filter"; then
    echo "scan of $image ($id) failed" >&2
    failed=1
  fi
done < <(awk 'NF && !seen[$0]++' <<<"$containers")

exit "$failed"
