# eos native book worker
The native worker is opt-in. Do not enable before validating both launchd jobs.
The old Compose definition and volumes remain the rollback target; Chaptarr remains
disabled. The cutover should preserve seeding obligations, not change how torrents
are acquired or registered.

## Staging and gate
- Build the native Darwin qBittorrent and Mousehole closures before touching Docker.
- Verify qBittorrent's portable profile layout with a throwaway profile, and verify a
  listen address of 127.0.0.1 for its Web UI. Confirm trackers/dht are never
  loaded during the fixture run. Verify Mousehole's web service and auth in an
  isolated fixture with injected network responses.
- Arrange a scoped, dynamic-seedbox-enabled Mousehole session through the owner's
  authenticated flow. Never paste it in chat, put it in a launchd environment or
  commit it. Store credentials as mode-0600 files in a mode-0700 local directory.
  Mousehole has no perk purchasing or indexer session sync; the previous setup
  did not have either perk enabled and Chaptarr is currently disabled.
- Verify the native peer listener/firewall handling before enabling it. The
  port number is still 51413, but the existing Compose file only maps the Web UI
  port, so reachability is not automatically equivalent. Don't add router,
  VPN, firewall or public sharing changes as part of this migration.
- Precopy the entire /data named-volume contents to the dedicated local APFS seed
  directory while torrents are stable and no downloads are running; do not
  overwrite existing files. Compare paths, lengths and hashes by a streaming
  manifest while Docker still runs. Check for case collisions, symlinks and
  relative paths before extraction, and use mode 0700 to protect the data.
  Leave the Docker copy and WIP files untouched.
- Don't create the qBittorrent-ready or mousehole/ready markers unless the
  corresponding staged service is actually ready. Both native services require
  their own readiness checks, and qBittorrent additionally checks Mousehole's
  readiness and password file so an incomplete paired migration won't quietly
  start only the downloader.

## Brief planned cutover
1. Confirm no transfers or new downloads are in flight and take an exact local
   qBittorrent snapshot of hashes, completion states, progress, category and tag
   assignment, paths, and seed times. Retain the full profile and both volumes.
2. Prevent the old launchd job's periodic restart; cleanly stop Docker qBittorrent
   and MouseTrap. Never run both IP updaters for the same session or the old and
   new torrent clients at the same time. After qBittorrent exits, snapshot the
   full portable profile including config, preferences and BT_backup. Recheck the
   on-disk data manifest for changes since precopy. Run relocate-profile.py only
   on the copied snapshot. Do not resume without all fastresume + metainfo.
3. Set both readiness markers, enable the opt-in switch, and start native launchd.
   Confirm qBittorrent loopback login with the current Web UI credential, compare
   every hash/progress/path/seed counter, and confirm the original private tracker
   accepts announce and seeding from the normal client. Validate Mousehole's
   authenticated local status and ensure the seedbox registration looks healthy
   in the owner's authenticated flow. Remux / library copies are unaffected.
4. If a critical check fails, stop native launchd jobs, restore the previous opt-in
   setting, and start the preserved Docker services with their original volumes.
   Do not delete Docker data, images, or the native staging copy in the cutover.
   Keep rollback until both services have held through a restart.

For the owner-only Mousehole preflight, use `stage-mousehole.sh` with the
built `/nix/store/.../bin/mousehole`. It requires an explicit `start` typed at the
Mac, opens an authenticated localhost-only Web UI on port 15010, and records
readiness only after the owner checks the dashboard and types `ready`. It
never needs the existing MouseTrap credential and does not start any launchd
service. Starting it does contact the external IP lookup, and entering a
session can update that registration: do not run it just to smoke-test.
