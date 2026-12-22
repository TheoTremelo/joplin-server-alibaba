#!/usr/bin/env bash
# Nightly Joplin Server backup: pg_dump -> local copy (7 days) -> OSS (write-only RAM user)
set -euo pipefail
umask 077
BACKUP_DIR=/var/backups/joplin
OSS_DEST=oss://YOUR-BUCKET/joplin/
STAMP=$(date +%F_%H%M)
DUMP="$BACKUP_DIR/joplin_$STAMP.dump"
mkdir -p "$BACKUP_DIR"
cd /opt/joplin
# Runs inside the db container; credentials come from the container environment
docker compose exec -T db sh -c 'pg_dump -U "$POSTGRES_USER" -d "$POSTGRES_DB" -Fc' > "$DUMP.tmp"
# Atomic rename: a partial dump can never be mistaken for a good one
mv "$DUMP.tmp" "$DUMP"
/usr/local/bin/ossutil cp -c /root/.ossutilconfig "$DUMP" "$OSS_DEST"
find "$BACKUP_DIR" -name 'joplin_*.dump' -mtime +7 -delete
ls -lh "$DUMP"
