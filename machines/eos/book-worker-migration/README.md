# eos native book worker
The Nix setting arms two idle launchd jobs. It does not start them or disable
the old Docker service. Both jobs check a shared local `cutover-active` marker;
the old launcher pauses automatically only while `suppress-legacy` exists.
The Compose definition and volumes remain the rollback target; Chaptarr remains disabled. The cutover should preserve seeding obligations, not change how torrents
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
  port number is still 51413, bound only to eos’s private IPv4 on en0, not
  IPv6, Tailscale or all interfaces. LAN ingress is intentional and approved;
  neither the router nor the firewall or network settings are changed.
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
1. Wait for Comin to activate the armed configuration. Run `cutover.sh`
   without arguments for a read-only service/seed check; use `--apply` only
   during the coordinated short downtime. Confirm no new downloads are in flight and take an exact local
   qBittorrent snapshot of hashes, completion states, progress, category and tag
   assignment, paths, and seed times. Retain the full profile and both volumes.
2. Publish `suppress-legacy` to prevent the old launchd job from restarting
   Docker; cleanly stop Docker qBittorrent
   and MouseTrap. Never run both IP updaters for the same session or the old and
   new torrent clients at the same time. After qBittorrent exits, snapshot the
   full portable profile including config, preferences and BT_backup. Recheck the
   on-disk data manifest for changes since precopy. Run relocate-profile.py only
   on the copied snapshot. Do not resume without all fastresume + metainfo.
3. Confirm both previous loopback listeners are gone. If a Colima forward
   remains after the container stop, use only `colima stop --profile book-worker`
   after the stopped Docker profile snapshot. Set the shared marker to start native launchd.
   Confirm qBittorrent loopback login with the current Web UI credential, compare
   every hash/progress/path/seed counter, and confirm the original private tracker
   accepts announce and seeding from the normal client. Validate Mousehole's
   authenticated local status and ensure the seedbox registration looks healthy
   in the owner's authenticated flow. Remux / library copies are unaffected.
4. If a critical check fails, the helper removes the shared marker, stops the
   exact native jobs, clears legacy suppression, and starts Docker on the original
   volumes. For a later manual rollback, use `cutover.sh --rollback`. Reverting
   the guarded Git changes is optional after service recovery, not the emergency path.
   Do not delete Docker data, images, or the native staging copy in the cutover.
   Keep rollback until both services have held through a restart.

For the owner-only Mousehole preflight, use `stage-mousehole.sh` with the
built `/nix/store/.../bin/mousehole`. It requires an explicit `start` typed at the
Mac, opens an authenticated localhost-only Web UI on port 15010, and records
readiness only after the owner checks the dashboard and types `ready`. It
never needs the existing MouseTrap credential and does not start any launchd
service. Starting it does contact the external IP lookup, and entering a
session can update that registration: do not run it just to smoke-test.
