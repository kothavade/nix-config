#!/usr/bin/env python3
"""Relocate a stopped, isolated COPIED qBittorrent profile from /data to APFS.

Do not run against the Docker source, a live profile, or the active Mac user's
default qBittorrent preferences. No torrent metainfo or login hash is printed.
"""
import argparse
import pathlib
import re
import tempfile
import os
import json


def decode(raw):
    def parser(i, depth=0):
        if depth > 40 or i >= len(raw):
            raise ValueError("invalid bencode nesting")
        c = raw[i:i+1]
        if c == b'i':
            k = raw.index(b'e', i)
            return int(raw[i+1:k]), k+1
        if c in (b'l', b'd'):
            arr = [] if c == b'l' else {}
            i += 1
            while raw[i:i+1] != b'e':
                key, i = parser(i, depth+1)
                if c == b'l':
                    arr.append(key)
                else:
                    if not isinstance(key, bytes) or key in arr:
                        raise ValueError("bad dictionary key")
                    arr[key], i = parser(i, depth+1)
            return arr, i+1
        colon = raw.index(b':', i)
        length = int(raw[i:colon])
        end = colon+1+length
        if length < 0 or end > len(raw):
            raise ValueError("bad string length")
        return raw[colon+1:end], end
    obj, end = parser(0)
    if end != len(raw) or not isinstance(obj, dict):
        raise ValueError("invalid fastresume root")
    return obj


def encode(x):
    if isinstance(x, bytes):
        return str(len(x)).encode() + b':' + x
    if isinstance(x, int):
        return b'i' + str(x).encode() + b'e'
    if isinstance(x, list):
        return b'l' + b''.join(map(encode, x)) + b'e'
    if isinstance(x, dict):
        return b'd' + b''.join(encode(k) + encode(x[k]) for k in sorted(x)) + b'e'
    raise TypeError(type(x))


def rewrite_paths(x, data):
    if isinstance(x, bytes):
        if x == b'/data' or x.startswith(b'/data/'):
            # Never rewrite data from an unrelated URL or a tracker secret.
            if b'..' in x.split(b'/'):
                raise ValueError("resume path escapes seed data root")
            return data + x[5:]
    elif isinstance(x, list):
        return [rewrite_paths(v, data) for v in x]
    elif isinstance(x, dict):
        return {k: rewrite_paths(v, data) for k, v in x.items()}
    return x


def set_section(text, name, values):
    # Newer Qt/qBittorrent stores the Web UI options under [WebUI], not
    # Preferences\\WebUI; preserve every unrelated setting and password hash.
    m = re.search(r'^\[' + re.escape(name) + r'\]\r?$', text, flags=re.M)
    original = ''
    if m:
        start = m.end()
        end_match = re.search(r'^\[', text[start:], flags=re.M)
        end = start + end_match.start() if end_match else len(text)
        original = text[start:end]
    else:
        start = end = len(text)
    kept = [ln for ln in original.strip('\r\n').splitlines()
            if ln.split('=', 1)[0] not in values]
    block = '\n' + '\n'.join(kept + [f'{k}={v}' for k, v in values.items()]) + '\n\n'
    if m:
        return text[:start] + block + text[end:]
    return text.rstrip() + f'\n\n[{name}]' + block


def atomic_write(path, raw):
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as f:
        f.write(raw)
        tmp = f.name
    os.replace(tmp, path)


def main():
    args = argparse.ArgumentParser(description=__doc__)
    args.add_argument("profile", type=pathlib.Path)
    args.add_argument("seed_data", type=pathlib.Path)
    args.add_argument("--expect-count", type=int, required=True)
    ns = args.parse_args()
    profile = ns.profile.resolve(strict=True)
    data_path = ns.seed_data.resolve(strict=True)
    if profile.name != "qbittorrent" or profile.parent.name != "book-worker-native":
        args.error("refusing paths other than the dedicated native staging profile")
    if not data_path.is_dir() or data_path.parent != profile.parent or data_path.name != "data":
        args.error("the data directory must be the native profile's data sibling")
    data = os.fsencode(data_path)
    conf_dir = profile/'qBittorrent/config'
    config = conf_dir/'qbittorrent.conf'
    resume = profile/'qBittorrent/data/BT_backup'
    fastresume = sorted(resume.glob("*.fastresume"))
    if len(fastresume) != ns.expect_count:
        args.error("fastresume count doesn't match the pre-cutover snapshot")
    lock = conf_dir/'lockfile'
    if lock.exists():
        args.error("lockfile still present: confirm both services are stopped before removing ONLY the copied lock file")
    edits = {}
    for f in fastresume:
        if not f.with_suffix(".torrent").is_file():
            args.error("missing metainfo for a copied resume file")
        raw = f.read_bytes()
        edited = rewrite_paths(decode(raw), data)
        migrated = encode(edited)
        if decode(migrated) != edited:
            args.error("fastresume did not round-trip")
        if migrated != raw:
            edits[f] = migrated
    text = config.read_text().replace("=/data/", f"={data_path}/").replace("=/data\n", f"={data_path}\n")
    if not re.search(r'^Password_PBKDF2=.+', text, flags=re.M):
        args.error("no existing Web UI credential hash; refusing to run")
    text = set_section(text, "WebUI", {"Address":"127.0.0.1","Port":"8080",
        "LocalHostAuth":"true","HostHeaderValidation":"true","CSRFProtection":"true"})
    text = set_section(text, "BitTorrent", {"Session\\Port":"51413","Session\\DHTEnabled":"false",
        "Session\\PeXEnabled":"false","Session\\LSDEnabled":"false"})
    text = set_section(text, "Network", {"PortForwardingEnabled":"false"})
    # CustomProfile on Darwin uses .ini; Linux uses .conf even though
    # both serialize QSettings in the same format. Keep the copied Linux
    # originals and write only their Darwin equivalents.
    edits[conf_dir/'qBittorrent.ini'] = text.encode()
    linux_data_settings = conf_dir/'qbittorrent-data.conf'
    if linux_data_settings.exists():
        text = linux_data_settings.read_text().replace("=/data/", f"={data_path}/")
        edits[conf_dir/'qBittorrent-data.ini'] = text.encode()
    for name in ("categories.json", "watched_folders.json"):
        p = conf_dir/name
        if not p.exists():
            continue
        def move(v):
            if isinstance(v, str):
                return os.fsdecode(rewrite_paths(os.fsencode(v), data))
            if isinstance(v, list):
                return [move(item) for item in v]
            if isinstance(v, dict):
                return {move(k): move(val) for k,val in v.items()}
            return v
        edits[p] = (json.dumps(move(json.loads(p.read_text())), ensure_ascii=False, indent=2)+"\n").encode()
    for path, updated in edits.items():
        if path.is_symlink():
            args.error("refusing to rewrite a symlink")
        atomic_write(path, updated)
    print(f"Relocated {len(fastresume)} copied resume records; metainfo untouched.")


if __name__ == "__main__":
    main()
