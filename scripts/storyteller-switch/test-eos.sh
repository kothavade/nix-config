#!/usr/bin/env bash
# Temporary, to be dropped before this branch is merged.
#
# Builds the native estie on the Mac mini and aligns a one-sentence audiobook through it, on the
# GPU. It runs beside the live worker, on another port that only this machine can reach, with a
# throwaway key. Run as the login user.
set -euo pipefail

rev=324a8ff23d5a848e29bfe2fa886d60ec6c645e4a
port=18765
dir="$HOME/storyteller-switch"
mkdir -p "$dir"
nix build "gitlab:kothavade/storyteller/$rev#estie" --out-link "$dir/estie"
estie="$dir/estie/bin/estie"
"$estie" --version

work=$(mktemp -d)
server=
cleanup() {
  [ -z "$server" ] || kill "$server" 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT
cd "$work"

mkdir -p audio book/META-INF book/OEBPS
say -o audio/one.wav --data-format=LEI16@22050 "Chapter one. The quick brown fox jumps over the lazy dog. Then it went home."
printf 'application/epub+zip' >book/mimetype
cat >book/META-INF/container.xml <<'XML'
<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>
XML
cat >book/OEBPS/content.opf <<'XML'
<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="i"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="i">urn:test</dc:identifier><dc:title>Test</dc:title><dc:creator>Test</dc:creator><dc:language>en</dc:language><meta property="dcterms:modified">2026-01-01T00:00:00Z</meta></metadata><manifest><item id="c" href="c.xhtml" media-type="application/xhtml+xml"/><item id="n" href="n.xhtml" media-type="application/xhtml+xml" properties="nav"/></manifest><spine><itemref idref="c"/></spine></package>
XML
cat >book/OEBPS/c.xhtml <<'XML'
<?xml version="1.0"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>c</title></head><body><h1>Chapter one.</h1><p>The quick brown fox jumps over the lazy dog. Then it went home.</p></body></html>
XML
cat >book/OEBPS/n.xhtml <<'XML'
<?xml version="1.0"?><html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><head><title>n</title></head><body><nav epub:type="toc"><ol><li><a href="c.xhtml">Chapter one</a></li></ol></nav></body></html>
XML
(cd book && zip -qX0 ../test.epub mimetype && zip -qXr ../test.epub META-INF OEBPS)

key=$(openssl rand -hex 16)
ESTIE_API_KEY=$key "$estie" serve --host 127.0.0.1 --port "$port" --device mlx >server.log 2>&1 &
server=$!
for _ in {1..30}; do
  # Any HTTP answer means that it is listening; without the key that is a 401.
  if curl -s -o /dev/null "http://127.0.0.1:$port/"; then break; fi
  sleep 1
done
sed -n 1,3p server.log

if ! "$estie" --audiobook audio --epub test.epub --output out.epub --engine ctc-server \
  --server-url "http://127.0.0.1:$port" --server-api-key "$key" --language en-US \
  --no-progress --log-level info --time; then
  tail -20 server.log
  exit 1
fi
clips=$(unzip -p out.epub '*.smil' | grep -o '<audio' | wc -l | tr -d ' ')
echo "Aligned $clips clips"
[ "$clips" -ge 2 ]
echo "PASS: native estie works on the GPU here"
echo "Live worker, untouched: $(launchctl print system/org.nixos.storyteller-worker 2>/dev/null | grep -m1 'state =' || echo 'not visible')"
