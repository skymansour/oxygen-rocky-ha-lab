#!/bin/bash
set -Eeuo pipefail
umask 077
dir=/var/lib/oxygen-ha-lab/backups
mkdir -p "$dir"
exec 9>"$dir/.backup.lock"
flock -x 9
tmp=$(mktemp "$dir/.partial.XXXXXXXX")
trap 'rm -f -- "$tmp"' EXIT
podman run --rm --network host --secret oxygen-ha-backup-client docker.io/library/mariadb:11.4 mariadb-dump --defaults-extra-file=/run/secrets/oxygen-ha-backup-client --single-transaction --skip-lock-tables --no-tablespaces --databases oxygen_ha_lab | gzip -n > "$tmp"
gzip -t "$tmp"
file="$dir/oxygen-$(date -u +%Y%m%dT%H%M%SZ)-${tmp##*.}.sql.gz"
mv -- "$tmp" "$file"
sha256sum "$file" > "$file.sha256"
printf '%s\n' "$file"
