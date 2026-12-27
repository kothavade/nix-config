#!/usr/bin/env bash
# One-time rewrite of container paths after Storyteller moves off /data.
# Safe to run on every boot: later runs are a no-op once the database is native.
set -euo pipefail

base="${STORYTELLER_BASE:-/var/lib/storyteller}"
data_dir="${STORYTELLER_DATA_DIR:-$base/data}"
db="$data_dir/storyteller.db"
backup_dir="${STORYTELLER_BACKUP_DIR:-$base/pre-native-backup}"
from_prefix="${STORYTELLER_FROM_PREFIX:-/data/}"
to_prefix="${STORYTELLER_TO_PREFIX:-/var/lib/storyteller/data/}"
anchor_json="${STORYTELLER_ANCHOR_JSON:-\"/var/lib/storyteller/data\"}"
service_user="${STORYTELLER_USER:-storyteller}"
service_group="${STORYTELLER_GROUP:-storyteller}"

stop_legacy_container() {
  if [ "${STORYTELLER_MIGRATE_SKIP_STOP:-}" = 1 ]; then
    return 0
  fi
  if command -v systemctl >/dev/null 2>&1; then
    systemctl stop podman-storyteller.service >/dev/null 2>&1 || true
  fi
  if command -v podman >/dev/null 2>&1; then
    podman stop storyteller >/dev/null 2>&1 || true
  fi
}

table_exists() {
  local table="$1"
  [ "$(sqlite3 "$db" "SELECT count(*) FROM sqlite_master WHERE type='table' AND name='$table';")" = 1 ]
}

prefix_count() {
  local table="$1" column="$2"
  sqlite3 "$db" "SELECT count(*) FROM $table WHERE $column LIKE '${from_prefix//\'/\'\'}%';"
}

needs_migration() {
  local table column count anchor
  for table_column in ebook:filepath audiobook:filepath readaloud:filepath import_rule:path; do
    table="${table_column%%:*}"
    column="${table_column##*:}"
    if ! table_exists "$table"; then
      echo "missing table $table in $db" >&2
      return 2
    fi
    count="$(prefix_count "$table" "$column")"
    if [ "$count" -gt 0 ]; then
      return 0
    fi
  done

  if table_exists settings; then
    anchor="$(sqlite3 "$db" "SELECT value FROM settings WHERE name = 'dataDirAnchor' ORDER BY created_at DESC LIMIT 1;")"
    case "$anchor" in
      '"/data"' | '"/data/"' | "/data" | "/data/")
        return 0
        ;;
    esac
  fi
  return 1
}

backup_database() {
  mkdir -p "$backup_dir"
  chmod 0700 "$backup_dir"
  if [ -e "$backup_dir/storyteller.db" ]; then
    echo "Keeping existing backup at $backup_dir/storyteller.db"
    return 0
  fi
  # .backup copies a consistent snapshot, including WAL contents.
  sqlite3 "$db" ".backup '$backup_dir/storyteller.db'"
  test -s "$backup_dir/storyteller.db"
}

fix_ownership() {
  if [ "${STORYTELLER_MIGRATE_SKIP_CHOWN:-}" = 1 ]; then
    return 0
  fi
  chown -R "$service_user:$service_group" "$data_dir"
}

rewrite_paths() {
  local from_len=$(( ${#from_prefix} + 1 ))
  sqlite3 "$db" <<SQL
PRAGMA foreign_keys = ON;
BEGIN IMMEDIATE;
UPDATE ebook
SET filepath = '${to_prefix}' || substr(filepath, $from_len)
WHERE filepath LIKE '${from_prefix}%';
UPDATE audiobook
SET filepath = '${to_prefix}' || substr(filepath, $from_len)
WHERE filepath LIKE '${from_prefix}%';
UPDATE readaloud
SET filepath = '${to_prefix}' || substr(filepath, $from_len)
WHERE filepath LIKE '${from_prefix}%';
UPDATE import_rule
SET path = '${to_prefix}' || substr(path, $from_len)
WHERE path LIKE '${from_prefix}%';
INSERT INTO settings (name, value)
VALUES ('dataDirAnchor', '${anchor_json}')
ON CONFLICT(name) DO UPDATE SET value = excluded.value;
COMMIT;
SQL
}

verify_rewrite() {
  local table column count leftover
  leftover=0
  for table_column in ebook:filepath audiobook:filepath readaloud:filepath import_rule:path; do
    table="${table_column%%:*}"
    column="${table_column##*:}"
    count="$(prefix_count "$table" "$column")"
    leftover=$((leftover + count))
  done
  if [ "$leftover" -ne 0 ]; then
    echo "path rewrite left $leftover rows with prefix $from_prefix" >&2
    return 1
  fi
  anchor="$(sqlite3 "$db" "SELECT value FROM settings WHERE name = 'dataDirAnchor' LIMIT 1;")"
  if [ "$anchor" != "$anchor_json" ]; then
    echo "dataDirAnchor is $anchor, expected $anchor_json" >&2
    return 1
  fi
}

stop_legacy_container

if [ ! -f "$db" ]; then
  echo "No Storyteller database at $db; skipping path migration."
  exit 0
fi

if needs_migration; then
  echo "Migrating Storyteller paths from $from_prefix to $to_prefix"
  backup_database
  fix_ownership
  rewrite_paths
  verify_rewrite
  # Snapshot filenames are SHA-1 hashes of the import path, so old files
  # would never be reused after the rewrite. Drop them and let the watcher
  # take a fresh snapshot of the native paths.
  if [ -d "$data_dir/.autoimport/watcher-snapshots" ]; then
    rm -rf "$data_dir/.autoimport/watcher-snapshots"
  fi
  fix_ownership
  echo "Storyteller path migration complete."
else
  status=$?
  if [ "$status" -eq 2 ]; then
    exit 1
  fi
  echo "Storyteller database already uses native paths."
fi
