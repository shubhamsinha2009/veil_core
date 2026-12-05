#!/usr/bin/env bash
set -euo pipefail

# Configuration (override via environment or /etc/veil/backup.env)
if [ -f /etc/veil/backup.env ]; then
    set -a
    # shellcheck disable=SC1091
    . /etc/veil/backup.env
    set +a
fi

BACKUP_ROOT="${BACKUP_ROOT:-/root/backups}"
DEV_DB="${DEV_DB:-/root/veil_data_dev/veil.db}"
PROD_DB="${PROD_DB:-/root/veil_data_prod/veil.db}"
DEV_UPLOADS="${DEV_UPLOADS:-/root/veil_uploads_dev}"
PROD_UPLOADS="${PROD_UPLOADS:-/root/veil_uploads_prod}"
RCLONE_REMOTE="${RCLONE_REMOTE:-r2}"
RCLONE_BUCKET="${RCLONE_BUCKET:-veil-backups}"
RETENTION_DAYS="${RETENTION_DAYS:-7}"
TIMESTAMP="$(date -u +%Y%m%d_%H%M%S)"

mkdir -p "$BACKUP_ROOT/dev" "$BACKUP_ROOT/prod"

upload_to_remote() {
    local file_path=$1
    local label=$2

    if command -v rclone >/dev/null 2>&1 && rclone listremotes 2>/dev/null | grep -q "^${RCLONE_REMOTE}:$"; then
        echo "Uploading $(basename "$file_path") ($label) to ${RCLONE_REMOTE}:${RCLONE_BUCKET}/${label}..."
        rclone copy "$file_path" "${RCLONE_REMOTE}:${RCLONE_BUCKET}/${label}" --s3-no-check-bucket
    fi
}

backup_env() {
    local source_db=$1
    local source_uploads=$2
    local target_dir=$3
    local label=$4

    mkdir -p "$target_dir"

    if [ -f "$source_db" ]; then
        local raw_backup="$target_dir/${label}_${TIMESTAMP}.db"
        local gz_backup="${raw_backup}.gz"
        echo "Starting SQLite hot backup for $label ($source_db)..."
        trap 'rm -f "$raw_backup"' RETURN

        sqlite3 -cmd ".timeout 5000" "$source_db" ".backup '$raw_backup'"
        gzip -f "$raw_backup"
        trap - RETURN

        echo "Database backup created: $gz_backup"
        upload_to_remote "$gz_backup" "$label"
    else
        echo "Warning: Source DB not found at $source_db (skipping DB backup for $label)" >&2
    fi

    if [ -d "$source_uploads" ]; then
        local uploads_archive="$target_dir/${label}_uploads_${TIMESTAMP}.tar.gz"
        echo "Archiving uploads directory for $label ($source_uploads)..."
        tar -C "$(dirname "$source_uploads")" -czf "$uploads_archive" "$(basename "$source_uploads")"
        echo "Uploads backup created: $uploads_archive"
        upload_to_remote "$uploads_archive" "$label"
    else
        echo "Info: Uploads directory not found at $source_uploads (skipping uploads backup for $label)"
    fi

    # Retain backups for RETENTION_DAYS days
    find "$target_dir" -type f \( -name "*.db.gz" -o -name "*.tar.gz" -o -name "*.gz" \) -mtime +"$RETENTION_DAYS" -delete
}

backup_env "$DEV_DB" "$DEV_UPLOADS" "$BACKUP_ROOT/dev" "dev"
backup_env "$PROD_DB" "$PROD_UPLOADS" "$BACKUP_ROOT/prod" "prod"

echo "All backups processed at $(date -u +%Y-%m-%dT%H:%M:%SZ)"
