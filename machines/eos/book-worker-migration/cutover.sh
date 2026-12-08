#!/bin/bash
# Run only after Comin has activated the armed-but-idle guarded Nix configuration.
# Default is preflight. --apply changes live services and requires coordination.
set -euo pipefail
umask 077
tools=$(cd "$(dirname "$0")" && pwd)
base="$HOME/.local/share/book-worker-native"
qbit=book-worker-qbittorrent-1
mouse=book-worker-mousetrap-1
legacy=system/org.nixos.eos-book-worker
native_qbt=system/org.nixos.eos-native-qbittorrent
native_mouse=system/org.nixos.eos-native-mousehole
docker=/nix/store/zvi0ydn3wai21j7s0lf8nrc7g79gzrk7-docker-29.9.3/bin/docker
colima=/nix/store/lwpl76a3f600nwimmn16k6ziscbrvifq-colima-0.10.3/bin/colima
export DOCKER_HOST="unix://$HOME/.colima/book-worker/docker.sock"
export COLIMA_HOME="$HOME/.colima"
launcher=$(/usr/libexec/PlistBuddy -c 'Print :ProgramArguments:0' /Library/LaunchDaemons/org.nixos.eos-book-worker.plist)
if [[ -x "$launcher" ]]; then
  # nix-darwin's writeShellApplication may install a thin executable wrapper with
  # the actual script in this same package. Require the guard in that package.
  legacy_dir=$(dirname "$launcher")
  /usr/bin/grep -l 'suppress-legacy' "$legacy_dir"/* >/dev/null || {
    echo 'The active Docker launcher is not the armed migration version.'; exit 2;
  }
else
  echo 'Legacy launcher is unavailable.'; exit 2
fi
pid_for() {
  /bin/launchctl print "$1" 2>/dev/null | /usr/bin/awk '$1=="pid" && $2=="=" && $3 ~ /^[0-9]+$/ {print $3;exit}' || true
}
forward_open() {
  /usr/sbin/lsof -nP -iTCP:8080 -iTCP:39842 -sTCP:LISTEN >/dev/null 2>&1
}
listener_names() {
  /usr/sbin/lsof -a -p "$1" -nP -iTCP:"$2" -sTCP:LISTEN -Fn |
    /usr/bin/awk '/^n/ {print substr($0,2)}' || true
}
verify_native_network() {
  local qpid mpid lan
  qpid=$(pid_for "$native_qbt")
  mpid=$(pid_for "$native_mouse")
  [[ -n "$qpid" && -n "$mpid" ]] || return 1
  lan=$(/sbin/ifconfig en0 | /usr/bin/awk '$1=="inet" && $2 ~ /^192[.]168[.]68[.]/ {print $2; exit}')
  [[ -n "$lan" && "$(listener_names "$qpid" 8080)" == 127.0.0.1:8080 &&
     "$(listener_names "$mpid" 39842)" == 127.0.0.1:39842 &&
     "$(listener_names "$qpid" 51413)" == "$lan:51413" ]] || return 1
  [[ "$(/usr/bin/curl -sS --max-time 2 -o /dev/null -w '%{http_code}' http://127.0.0.1:39842/state)" == 401 ]]
}
stop_native() {
  local job pid
  for job in "$native_qbt" "$native_mouse"; do
    pid=$(pid_for "$job")
    [[ -z "$pid" ]] || kill -TERM "$pid" 2>/dev/null || true
  done
  for i in {1..30}; do
    [[ -z "$(pid_for "$native_qbt")" && -z "$(pid_for "$native_mouse")" ]] && return 0
    sleep 1
  done
  return 1
}
rollback() {
  trap - EXIT
  rm -f "$base/cutover-active"
  if ! stop_native; then
    echo 'Rollback halted safely: a native job still runs; legacy remains suppressed.' >&2
    exit 3
  fi
  rm -f "$base/suppress-legacy"
  "$launcher"
  echo 'Legacy launcher rerun; check both Docker services in the original profile.' >&2
}
if [[ "${1:-}" == "--rollback" ]]; then
  rollback
  exit 0
fi
[[ "$#" -le 1 && ( -z "${1:-}" || "$1" == "--apply" ) ]] || exit 2
/bin/launchctl print "$native_qbt" >/dev/null
/bin/launchctl print "$native_mouse" >/dev/null
[[ -z "$(pid_for "$native_qbt")" && -z "$(pid_for "$native_mouse")" ]]
[[ ! -e "$base/cutover-active" && ! -e "$base/suppress-legacy" &&
   ! -e "$base/qbittorrent" && ! -e "$base/qbittorrent-ready" ]]
[[ -f "$base/mousehole/ready" && -s "$base/mousehole/webui-password" &&
   "$(/usr/bin/plutil -extract lastMamContact.ipUpdate.success raw -o - "$base/mousehole/state.json" 2>/dev/null)" == true ]]
/usr/sbin/lsof -nP -iTCP:15010 -sTCP:LISTEN >/dev/null 2>&1 && {
  echo 'Mousehole setup listener is still open; stop the setup instance first.'; exit 2;
}
test -d "$base/data" && test -s "$base/data.sha256.tsv"
count=$(wc -l < "$base/data.sha256.tsv" | tr -d ' ')
actual=$(find "$base/data" -type f | wc -l | tr -d ' ')
[[ "$count" == 69 && "$actual" == "$count" ]]
# Derive the approved private LAN before starting downtime.
test -n "$(/sbin/ifconfig en0 | /usr/bin/awk '$1=="inet" && $2 ~ /^192[.]168[.]68[.]/ {print $2;exit}')"
snapshot=$(mktemp -d "$base/.cutover-snapshot.XXXXXX")/before.json
/usr/bin/python3 "$tools/verify-seeds.py" capture "$snapshot"
printf 'Baseline saved at %s\n' "$snapshot"
if [[ "${1:-}" != "--apply" ]]; then
  echo 'Preflight only; no live services touched.'
  exit 0
fi

# Suppress only our dedicated legacy watchdog; if a periodic invocation was
# already in flight, wait for that exact job to finish before stopping Docker.
: > "$base/suppress-legacy"
trap '[[ $? == 0 ]] || rollback' EXIT
trap 'exit 130' INT TERM
for i in {1..20}; do
  [[ -z "$(pid_for "$legacy")" ]] && break
  sleep 1
done
[[ -z "$(pid_for "$legacy")" ]]
"$docker" stop "$qbit" "$mouse"
for c in "$qbit" "$mouse"; do
  [[ "$("$docker" inspect --format '{{.State.Running}} {{.State.OOMKilled}}' "$c")" == "false false" ]]
done
[[ "$("$docker" inspect --format '{{.State.ExitCode}}' "$qbit")" == 0 ]]

# Copy only the known stopped profile, not the MouseTrap credential. Keep the
# original Docker volumes and the old profile for unconstrained rollback.
stage=$(mktemp -d "$base/.qbittorrent-profile.XXXXXX")
"$docker" cp "$qbit:/config/qBittorrent" "$stage/"
mv "$stage" "$base/qbittorrent"
/usr/bin/python3 "$tools/relocate-profile.py" "$base/qbittorrent" "$base/data" --expect-count 16
: > "$base/qbittorrent-ready"

# Colima can retain SSH forwards briefly after containers exit. No generic ssh
# processes are killed, and no other Colima profile is touched.
for i in {1..8}; do
  forward_open || break
  sleep 1
done
if forward_open; then
  "$colima" stop --profile book-worker
fi
if forward_open; then
  echo 'Loopback ports are still occupied; not activating native mode.' >&2
  exit 2
fi
: > "$base/cutover-active"

# Verify current qBittorrent login, exact files/paths and seeding after the
# normal client's tracker announce. Mousehole's local health must also respond.
for i in {1..24}; do
  if verify_native_network && /usr/bin/python3 "$tools/verify-seeds.py" compare "$snapshot" &&
     /usr/bin/curl -fsS --max-time 2 http://127.0.0.1:39842/health >/dev/null; then
    echo 'Paired native cutover verified. Original Docker volumes retained.'
    exit 0
  fi
  sleep 3
done
echo 'Native verification did not finish; rolling back to the preserved Docker setup.' >&2
exit 4
