#!/usr/bin/env bash
# Temporary, to be dropped before this branch is merged.
#
# Builds the native Storyteller server on eris and starts it on a copy of the live database, the
# way storyteller.nix will. The live container keeps running and nothing of it is written to:
# the database is copied with SQLite's online backup, the books are only mounted read-only, and the
# rehearsal has no network beyond itself. Prints counts, never titles. Run as root.
set -euo pipefail

rev=324a8ff23d5a848e29bfe2fa886d60ec6c645e4a
base=/var/lib/storyteller
live=$base/data
dir=/var/tmp/storyteller-rehearsal
unit=storyteller-rehearsal

[ "$(id -u)" = 0 ] || { echo "Run this with sudo." >&2; exit 1; }
if [ -e "$dir" ]; then
  echo "$dir is left over from an earlier run; look at it and remove it first." >&2
  exit 1
fi

# Same derivation that the switch will use, so this also saves building it then. The link keeps it
# from being garbage collected.
package=${STORYTELLER_PACKAGE:-}
if [ -z "$package" ]; then
  nix build "gitlab:kothavade/storyteller/$rev#storyteller-server" --out-link /var/tmp/storyteller-server
  package=$(readlink -f /var/tmp/storyteller-server)
fi
sqlite3=$(nix build --no-link --print-out-paths nixpkgs#sqlite.bin 2>/dev/null)/bin/sqlite3

install -d -m 0700 -o 1000 -g 1000 "$dir"
free_kb=$(df --output=avail "$dir" | tail -1)
db_kb=$(du -k "$live/storyteller.db" | cut -f1)
[ "$free_kb" -gt $((db_kb * 3 + 1048576)) ] || { echo "Not enough disk space." >&2; exit 1; }
"$sqlite3" -bail "file:$live/storyteller.db?mode=ro" ".backup '$dir/storyteller.db'"
[ ! -d "$live/.autoimport" ] || cp -a "$live/.autoimport" "$dir/"

# Everything else in the data directory is mounted read-only, apart from what the server writes.
binds=()
for path in "$live"/*; do
  name=${path##*/}
  case $name in
    storyteller.db* | logs | tmp | cache | image-cache | backups | uploads) continue ;;
  esac
  if [ -d "$path" ]; then mkdir "$dir/$name"; else touch "$dir/$name"; fi
  binds+=(-p "BindReadOnlyPaths=$path:/data/$name")
done
chown -R 1000:1000 "$dir"

summary() {
  for table in book ebook audiobook readaloud user collection import_rule position; do
    echo "$table: $("$sqlite3" "file:$1?mode=ro" "SELECT count(*) FROM $table" 2>/dev/null || echo -)"
  done
  "$sqlite3" "file:$1?mode=ro" "
    SELECT 'files under /data: ' || count(*) FROM (
      SELECT filepath FROM ebook UNION ALL SELECT filepath FROM audiobook UNION ALL
      SELECT filepath FROM readaloud) WHERE filepath LIKE '/data/%';
    SELECT 'files elsewhere: ' || count(*) FROM (
      SELECT filepath FROM ebook UNION ALL SELECT filepath FROM audiobook UNION ALL
      SELECT filepath FROM readaloud) WHERE filepath NOT LIKE '/data/%';
    SELECT 'data directory: ' || value FROM settings WHERE name = 'dataDirAnchor';"
}
summary "$dir/storyteller.db" >"$dir/before.txt"

mkdir -p /data # Only a mount point; storyteller.nix creates it too.
trap 'systemctl stop $unit 2>/dev/null || true' EXIT
systemctl reset-failed "$unit" 2>/dev/null || true
systemd-run --quiet --unit="$unit" --collect \
  -p User=1000 -p "BindPaths=$dir:/data" "${binds[@]}" -p ReadWritePaths=/data \
  -p ProtectSystem=strict -p ProtectHome=yes -p PrivateTmp=yes -p PrivateNetwork=yes \
  -p NoNewPrivileges=yes -p CapabilityBoundingSet= -p RestrictNamespaces=yes -p UMask=0027 \
  -p SystemCallFilter=@system-service -p 'SystemCallFilter=~@privileged' -p SystemCallErrorNumber=EPERM \
  -p "LoadCredential=secret-key:$base/secret-key" \
  -E STORYTELLER_SECRET_KEY_FILE="/run/credentials/$unit.service/secret-key" \
  -E STORYTELLER_DATA_DIR=/data -E XDG_DATA_HOME=/data -E HOSTNAME=127.0.0.1 \
  -E PORT=8001 -E READIUM_PORT=8002 \
  "$package/bin/storyteller-server"

inside() { nsenter -t "$(systemctl show -P MainPID "$unit")" -n -m "$@"; }
curl=$(readlink -f "$(type -P curl)")
ls=$(dirname "$(readlink -f "$(type -P ls)")")/ls
status=
for _ in {1..60}; do
  systemctl is-active --quiet "$unit" || break
  status=$(inside "$curl" -sL -o /dev/null -w '%{http_code}' http://127.0.0.1:8001/login 2>/dev/null || true)
  [ "$status" != 200 ] || break
  sleep 1
done
echo "Login page: ${status:-no answer}"
# Long enough for the watchers to react to a library that looks different.
sleep 30
readium=$(inside "$curl" -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8002/ || true)
echo "Readium: $readium"

missing=0 total=0
while IFS= read -r path; do
  total=$((total + 1))
  # As the server's user, in the server's view of the file system.
  inside --setuid 1000 --setgid 1000 "$ls" -d "$path" >/dev/null 2>&1 </dev/null || missing=$((missing + 1))
done < <("$sqlite3" "file:$dir/storyteller.db?mode=ro" "
  SELECT filepath FROM ebook WHERE filepath LIKE '/data/%' UNION ALL
  SELECT filepath FROM audiobook WHERE filepath LIKE '/data/%' UNION ALL
  SELECT filepath FROM readaloud WHERE filepath LIKE '/data/%'")
echo "Book files: $total listed, $missing not found"

active=$(systemctl is-active "$unit" || true)
systemctl stop "$unit"
summary "$dir/storyteller.db" >"$dir/after.txt"
cat "$dir/after.txt"
echo "Errors logged: $(cat "$dir"/logs/*.log | grep -cE '"level":(50|60)' || true)"
cat "$dir"/logs/*.log | grep -E '"level":(50|60)' | sed -E 's/.*"msg":"([^"]{0,120}).*/  \1/' | sort | uniq -c | head || true
echo "Live container: $(systemctl is-active podman-storyteller.service || true)"

if [ "$active" = active ] && [ "$status" = 200 ] && [ "$readium" != 000 ] && diff "$dir/before.txt" "$dir/after.txt"; then
  echo "PASS: the native server runs on a copy of this library and leaves it unchanged"
else
  echo "FAIL: compare $dir/before.txt and after.txt, and see $dir/logs" >&2
  exit 1
fi
echo "The copy is still in $dir"
