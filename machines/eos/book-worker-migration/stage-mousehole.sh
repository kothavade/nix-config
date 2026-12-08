#!/bin/bash
# OWNER-RUN only. Starting the app makes its normal upstream IP lookup;
# entering a dynamic seedbox session can update its registration.
set -euo pipefail
umask 077
[[ $# == 1 && "$1" == /nix/store/*/bin/mousehole && -x "$1" ]] ||
  { echo 'Usage: bash stage-mousehole.sh /nix/store/.../bin/mousehole'; exit 2; }
app="$1"
state="$HOME/.local/share/book-worker-native/mousehole"
[[ ! -L "$state" ]] || { echo 'Refusing a symlinked state directory.'; exit 2; }
mkdir -p "$state"
chmod 700 "$state"
pass="$state/webui-password"
[[ ! -L "$pass" ]] || { echo 'Refusing a symlinked password file.'; exit 2; }
if [[ ! -e "$pass" ]]; then
  ( set -o noclobber; /usr/bin/openssl rand -hex 24 > "$pass" )
fi
[[ -O "$pass" && -s "$pass" ]] || { echo 'Not using an invalid password file.'; exit 2; }
chmod 600 "$pass"
printf '%s\n' 'This starts a private Mousehole setup UI at http://127.0.0.1:15010.' \
  'Mousehole will do its normal upstream IP lookup. Your current services stay running.' \
  'Use a NEW separately scoped dynamic seedbox session, never the current MouseTrap session.' \
  'If only one registration is allowed, stop here and wait for the coordinated cutover.'
read -r -p 'Type start to continue: ' answer
[[ "$answer" == start ]] || exit 0
if /usr/sbin/lsof -nP -iTCP:15010 -sTCP:LISTEN >/dev/null 2>&1; then
  echo 'Port 15010 is already occupied; not starting another instance.'
  exit 1
fi
export MOUSEHOLE_PORT=15010
export MOUSEHOLE_STATE_DIR_PATH="$state"
export MOUSEHOLE_AUTH_PASSWORD_FILE="$pass"
export MOUSEHOLE_ALLOWED_HOSTS=127.0.0.1,localhost
"$app" >"$state/setup.log" 2>&1 &
pid=$!
trap 'kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true' EXIT
trap 'exit 130' INT TERM
logged=0
for i in 1 2 3 4 5 6 7 8 9 10; do
  if /usr/bin/curl -sS --max-time 1 http://127.0.0.1:15010/health -o /dev/null 2>/dev/null; then logged=1; break; fi
  kill -0 "$pid" 2>/dev/null || break
  sleep 1
done
[[ "$logged" == 1 ]] || { echo "Mousehole did not start. Inspect the local setup log."; exit 1; }
if [[ "${MOUSEHOLE_SETUP_NO_OPEN:-}" != 1 ]]; then
  /usr/bin/pbcopy < "$pass"
  /usr/bin/open http://127.0.0.1:15010/web
  echo 'The local Web UI password is on your clipboard. Paste it into Mousehole.'
else
  echo 'Open http://127.0.0.1:15010/web on this Mac; the local password is in the private webui-password file.'
fi
printf '%s\n' \
  'Enter your fresh scoped seedbox session, then verify the successful update in the UI.' \
  'The setup instance stops when you exit this script; the verified state remains local.'
read -r -p 'Type ready only when the UI confirms a successful update (or press Enter to exit): ' answer
if [[ "$answer" == ready && -s "$state/state.json" &&
      "$(/usr/bin/plutil -extract lastMamContact.ipUpdate.success raw -o - "$state/state.json" 2>/dev/null || true)" == true ]]; then
  chmod 600 "$state/state.json"
  : > "$state/ready"
  echo 'Mousehole credential readiness recorded locally. No production cutover was performed.'
else
  echo 'Readiness was not recorded. No production cutover was performed.'
fi
