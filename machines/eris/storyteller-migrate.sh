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
snapshot_dir="$data_dir/.autoimport/watcher-snapshots"

sqlite() {
  sqlite3 -bail "$@"
}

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
  [ "$(sqlite "$db" "SELECT count(*) FROM sqlite_master WHERE type='table' AND name='$table';")" = 1 ]
}

prefix_count() {
  local table="$1" column="$2"
  sqlite "$db" "SELECT count(*) FROM $table WHERE $column LIKE '${from_prefix//\'/\'\'}%';"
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
    anchor="$(sqlite "$db" "SELECT value FROM settings WHERE name = 'dataDirAnchor' ORDER BY created_at DESC LIMIT 1;")"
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
  sqlite "$db" ".backup '$backup_dir/storyteller.db'"
  test -s "$backup_dir/storyteller.db"
}

fix_ownership() {
  if [ "${STORYTELLER_MIGRATE_SKIP_CHOWN:-}" = 1 ]; then
    return 0
  fi
  chown -R "$service_user:$service_group" "$data_dir"
}

sha1_hex() {
  local hash
  hash="$(printf '%s' "$1" | sha1sum)"
  printf '%s' "${hash%% *}"
}

rewrite_prefix() {
  local path="$1"
  printf '%s%s' "$to_prefix" "${path#"$from_prefix"}"
}

collect_watch_paths() {
  sqlite "$db" "SELECT path FROM import_rule WHERE path LIKE '${from_prefix}%' OR path LIKE '${to_prefix}%';"
}

rewrite_paths() {
  local from_len=$(( ${#from_prefix} + 1 ))
  # UPDATE does not evaluate settings.uuid DEFAULT (uuid()). Storyteller
  # registers uuid() on its own connection; the sqlite3 CLI does not.
  # If dataDirAnchor is absent, leave it absent: Storyteller writes it on startup.
  sqlite "$db" <<SQL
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
UPDATE settings
SET value = '${anchor_json}'
WHERE name = 'dataDirAnchor';
COMMIT;
SQL
}

rename_watcher_snapshot() {
  local old_path="$1" new_path="$2"
  local old_file new_file
  old_file="$snapshot_dir/$(sha1_hex "$old_path").snapshot"
  new_file="$snapshot_dir/$(sha1_hex "$new_path").snapshot"
  if [ -f "$old_file" ] && [ ! -e "$new_file" ]; then
    mv "$old_file" "$new_file"
  fi
}

rename_watcher_snapshots() {
  local old_path new_path
  if [ ! -d "$snapshot_dir" ]; then
    return 0
  fi
  # Snapshot filenames are SHA-1 hashes of the watched directory. After the
  # path rewrite those hashes change, so move each file to the new name.
  # Dropping them would make Storyteller treat every watch root as unseen and
  # run a full scan, including orphaned books.
  while IFS= read -r old_path; do
    [ -n "$old_path" ] || continue
    case "$old_path" in
      "$from_prefix"*)
        rename_watcher_snapshot "$old_path" "$(rewrite_prefix "$old_path")"
        ;;
      "$to_prefix"*)
        # Recover a half-migrated database whose paths were rewritten already.
        rename_watcher_snapshot "${from_prefix}${old_path#"$to_prefix"}" "$old_path"
        ;;
    esac
  done <<<"$1"
  rename_watcher_snapshot "${from_prefix}assets" "${to_prefix}assets"
}

verify_rewrite() {
  local table column count leftover anchor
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
  if ! table_exists settings; then
    return 0
  fi
  anchor="$(sqlite "$db" "SELECT value FROM settings WHERE name = 'dataDirAnchor' LIMIT 1;")"
  if [ -z "$anchor" ]; then
    return 0
  fi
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
  watch_paths="$(collect_watch_paths)"
  rewrite_paths
  verify_rewrite
  rename_watcher_snapshots "$watch_paths"
  fix_ownership
  echo "Storyteller path migration complete."
else
  status=$?
  if [ "$status" -eq 2 ]; then
    exit 1
  fi
  echo "Storyteller database already uses native paths."
fi
