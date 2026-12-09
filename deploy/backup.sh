#!/usr/bin/env bash
# Run from the deployment host. Requires Docker Compose, flock and GNU coreutils.
# The resulting DB dump contains sensitive account records: encrypt off-host.
set -Eeuo pipefail
umask 077
cd -- "$(dirname -- "${BASH_SOURCE[0]}")"
[[ $# == 1 ]] || { echo "usage: bash backup.sh /absolute/backup-directory" >&2; exit 2; }
[[ "$1" == /* ]] || { echo "backup directory must be absolute" >&2; exit 2; }
mkdir -p -- "$1"
dest=$(realpath -- "$1")
exec 9>.backup.lock
flock -n 9 || { echo "another backup/maintenance is running" >&2; exit 1; }
stamp=$(date -u +%Y%m%dT%H%M%SZ)
final="$dest/cavey-$stamp"
[[ ! -e "$final" ]] || { echo "backup already exists" >&2; exit 1; }
tmp=$(mktemp -d "$dest/.cavey-$stamp.XXXXXX")
restart=0
cleanup() {
  local code=$?
  trap - EXIT
  if [[ $restart == 1 ]]; then
    docker compose start api >&2 || { echo "API restart failed; run docker compose start api" >&2; code=1; }
  fi
  if [[ -d "$tmp" ]]; then rm -rf -- "$tmp"; fi
  exit "$code"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
# Refuse plaintext deployments: do not create an unencrypted media archive.
# Compose config is read via JSON, without sourcing arbitrary .env contents.
config=$(docker compose config --format json)
printf '%s' "$config" | python3 -c '
import json,os,sys
c=json.load(sys.stdin)["services"]["api"]
if str(c["environment"].get("CAVEY_E2EE_REQUIRED","")).lower()!="true":
    sys.exit("encrypted-only deployment required")
roots=[v["source"] for v in c["volumes"] if v["target"]=="/data" and v["type"]=="bind"]
if len(roots)!=1: sys.exit("expected one /data bind mount")
root=os.path.realpath(roots[0]); dest=os.path.realpath(sys.argv[1])
if os.path.commonpath([root,dest]) in (root,dest):
    sys.exit("backup and media directories must not overlap")
' "$dest"
unset config
# Stop writes and wait for graceful shutdown; do not run any other CLI writer
# or manually edit the volume during this maintenance window.
if [[ -n "$(docker compose ps --status running -q api)" ]]; then
  restart=1
  docker compose stop api >&2
fi
docker compose run --rm --no-deps -T api storage-verify >&2
docker compose exec -T db pg_dump -U cavey -d cavey -Fc --no-owner --no-acl >"$tmp/db.dump"
docker compose exec -T db pg_restore --list <"$tmp/db.dump" >"$tmp/db.contents"
docker compose run --rm --no-deps -T --entrypoint tar api -C /data -cf - objects staging >"$tmp/media.tar"
tar -tf "$tmp/media.tar" >"$tmp/media.contents"
printf 'Cavey backup v1\nUTC: %s\nEncrypted media; database contains sensitive account information.\n' "$stamp" >"$tmp/README.txt"
(
  cd -- "$tmp"
  sha256sum db.dump db.contents media.tar media.contents README.txt >SHA256SUMS
  sha256sum --check SHA256SUMS
)
# The destination must be on a filesystem with enough space for a full copy.
# Move only a fully verified set into the final directory.
mv -T -- "$tmp" "$final"
echo "Backup created: $final"
