#!/usr/bin/env bash
# Temporary. Builds the proposed Storyteller packages on a Mac, and aligns a
# five-sentence audiobook with each of them:
#
# 1. estie, as a worker
# 2. the whole server, which transcribes by itself
#
# Both have to use the GPU. Everything runs from a temporary directory, on ports
# that only this machine can reach. No service or library is touched. Run it as
# the login user.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
base=$(cat "$here/base")
device=${DEVICE:-mlx}
model=${MODEL:-}
worker_port=18765
port=18801
readium_port=18802

out="$HOME/storyteller-mac-test"
mkdir -p "$out"
work=$(mktemp -d)
work=$(cd "$work" && pwd -P)
pids=()
cleanup() {
  for pid in ${pids[@]+"${pids[@]}"}; do kill "$pid" 2>/dev/null || true; done
  wait 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT

fail() {
  echo "FAIL: $1"
  shift
  for log in "$@"; do echo "--- $log"; tail -60 "$log" || true; done
  exit 1
}

echo "== Source"
export GIT_LFS_SKIP_SMUDGE=1
git init -q "$work/src"
cd "$work/src"
git fetch -q --depth 1 https://gitlab.com/storyteller-platform/storyteller.git "$base"
git checkout -q FETCH_HEAD
git apply --index "$here/proposal.patch"
echo "Tree $(git write-tree)"

echo "== Build"
for package in estie storyteller-server; do
  nix build "git+file://$work/src#$package" --out-link "$out/$package" -L \
    >"$out/build-$package.log" 2>&1 || fail "$package doesn't build" "$out/build-$package.log"
  echo "Built $(readlink "$out/$package")"
done
estie="$out/estie/bin/estie"
"$estie" --version

echo "== Test book"
mkdir -p "$work/in/book" "$work/book/META-INF" "$work/book/OEBPS"
if [ -n "${AUDIO:-}" ]; then
  cp "$AUDIO" "$work/in/book/one.wav"
else
  say -o "$work/in/book/one.wav" --data-format=LEI16@22050 "Chapter one. The old man walked slowly down the road to the river. He sat on a stone and watched the water for a long time. When the sun went down, he stood up and went home to his family. In the morning, it was raining, and the river was much higher than before."
fi
cd "$work/book"
printf 'application/epub+zip' >mimetype
cat >META-INF/container.xml <<'XML'
<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>
XML
cat >OEBPS/content.opf <<'XML'
<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="i"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="i">urn:test</dc:identifier><dc:title>Test</dc:title><dc:creator>Test</dc:creator><dc:language>en</dc:language><meta property="dcterms:modified">2026-01-01T00:00:00Z</meta></metadata><manifest><item id="c" href="c.xhtml" media-type="application/xhtml+xml"/><item id="n" href="n.xhtml" media-type="application/xhtml+xml" properties="nav"/></manifest><spine><itemref idref="c"/></spine></package>
XML
cat >OEBPS/c.xhtml <<'XML'
<?xml version="1.0"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>c</title></head><body><h1>Chapter one.</h1><p>The old man walked slowly down the road to the river. He sat on a stone and watched the water for a long time. When the sun went down, he stood up and went home to his family. In the morning, it was raining, and the river was much higher than before.</p></body></html>
XML
cat >OEBPS/n.xhtml <<'XML'
<?xml version="1.0"?><html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><head><title>n</title></head><body><nav epub:type="toc"><ol><li><a href="c.xhtml">Chapter one</a></li></ol></nav></body></html>
XML
zip -qX0 "$work/in/book/test.epub" mimetype
zip -qXr "$work/in/book/test.epub" META-INF OEBPS
cd "$work"

clips() { unzip -p "$1" '*.smil' | grep -o '<audio' | wc -l | tr -d ' '; }
wait_for() {
  for _ in {1..60}; do
    if curl -s -o /dev/null "$1"; then return; fi
    sleep 1
  done
  return 1
}

echo "== 1. estie on $device"
key=$(openssl rand -hex 16)
ESTIE_API_KEY=$key "$estie" serve --host 127.0.0.1 --port "$worker_port" --device "$device" \
  >"$out/estie.log" 2>&1 &
pids+=($!)
wait_for "http://127.0.0.1:$worker_port/" || fail "estie doesn't start" "$out/estie.log"
"$estie" --audiobook in/book --epub in/book/test.epub --output estie.epub --engine ctc-server \
  --server-url "http://127.0.0.1:$worker_port" --server-api-key "$key" --language en-US ${model:+--model "$model"} \
  --no-progress --log-level info --time >"$out/estie-align.log" 2>&1 ||
  fail "estie doesn't align" "$out/estie-align.log" "$out/estie.log"
count=$(clips estie.epub)
[ "$count" -ge 2 ] || fail "estie aligned $count clips" "$out/estie-align.log"
grep -q "device: $device" "$out/estie-align.log" || fail "estie didn't use $device" "$out/estie-align.log"
echo "PASS: estie aligned $count clips on $device"

echo "== 2. server on $device"
mkdir -p data
openssl rand -base64 48 >secret
rm -f "$out/server.log"
STORYTELLER_SECRET_KEY_FILE="$work/secret" STORYTELLER_DATA_DIR="$work/data" \
  HOSTNAME=127.0.0.1 PORT=$port READIUM_PORT=$readium_port \
  "$out/storyteller-server/bin/storyteller-server" >"$out/server-start.log" 2>&1 &
pids+=($!)
logs() { cat "$work"/data/logs/storyteller-*.log 2>/dev/null | sed -n '/Starting app/,$p' >"$out/server.log" || true; }
wait_for "http://127.0.0.1:$port/" || { logs; fail "the server doesn't start" "$out/server-start.log" "$out/server.log"; }

node=$(nix-store -q --references "$(readlink "$out/storyteller-server")" | grep -m1 nodejs)/bin
"$node/node" "$here/align-on-server.mjs" "http://127.0.0.1:$port" "$work" "$device" "$model" 2>"$out/driver.log" ||
  { logs; fail "the server doesn't align" "$out/driver.log" "$out/server.log"; }
logs
grep -q "device: $device" "$out/server.log" || fail "the server didn't use $device" "$out/server.log"
count=$(clips server.epub)
[ "$count" -ge 2 ] || fail "the server aligned $count clips" "$out/server.log"
echo "PASS: the server aligned $count clips on $device"
echo "Live worker, untouched: $(launchctl print system/org.nixos.storyteller-worker 2>/dev/null | grep -m1 'state =' || echo 'not visible')"
