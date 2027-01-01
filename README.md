# Nix Config

One flake for all my machines:

| Host     | What                   | Config                           |
| -------- | ---------------------- | -------------------------------- |
| `apollo` | MacBook Pro            | nix-darwin + home-manager        |
| `eos`    | M4 Mac mini            | nix-darwin + home-manager        |
| `eris`   | Oracle Cloud A1 server | NixOS + home-manager (fish only) |

- `home/` is shared by every machine (just fish); `home/darwin.nix` adds the Mac-only bits.
- Macs offload Linux builds to eris (`modules/darwin/builders.nix`).
- Homebrew uses `cleanup = "zap"`: anything not listed gets uninstalled on switch.

## Deploying

Push to `main`: [comin](https://github.com/nlewo/comin) on every machine pulls it and switches
within a minute. Push to `testing-<hostname>` to try something on one machine first.
`comin status` shows what each machine is running.

A new kernel or initrd needs a restart, which eris does by itself at 4 AM
(`machines/eris/reboot-if-needed.nix`). If it can't, `reboot-if-needed.service` shows up under
`failed_units` in its deploy report.

### Checking a deploy

CI only evaluates, so a green run does not mean a machine built or switched. eris and eos report
that themselves (`modules/shared/deploy-report.nix`): within about two minutes of a deploy ending,
each commits the outcome to its own branch of the private repo `kothavade/deploy-reports`.

```sh
gh api 'repos/kothavade/deploy-reports/contents/report.json?ref=eris' -H 'Accept: application/vnd.github.raw'
```

A commit is live on a machine when `result` is `ok` and `running_commit` is that commit or a later
one. Otherwise `result` says what stopped it, with the reason in `error` and in `log.txt` beside it.
`not on the latest commit` that lasts means comin skipped the commit. Nothing new at all means the
machine is off, offline or still building. `services` holds the state of the services listed in
`deployReport.services`.

To add a machine, register its host key and set `deployReport.enable`:
`gh repo deploy-key add /etc/ssh/ssh_host_ed25519_key.pub -R kothavade/deploy-reports --allow-write -t $(hostname -s)`

Inputs other than Storyteller are bumped weekly by CI (`.github/workflows/update-flake-lock.yml`),
which commits to `main` only if every machine still evaluates and comin's Darwin activation tests
pass.

Upstream comin supports Darwin generations with or without `activate-user`. CI checks
both forms, including activation failures, using temporary generations. Keep the no-op
`activate-user` shim until every Mac can deploy with the updated agent.

On each Mac, run `make switch` once from a graphical terminal with App Management access
to install the stable comin launcher. Add `/Library/PrivilegedHelperTools/Comin Deploy.app`
under Privacy & Security → Full Disk Access in System Settings, or enable App Management
for Comin Deploy if it appears there. The launcher stays in place as comin and its Nix
dependencies update.

Darwin switches refresh Homebrew and upgrade the packages in the Brewfile, including
self-updating casks. During that step the Homebrew owner can run commands as root without
a password so package installers can run unattended. The switch removes the rule when
Homebrew exits, and the rule expires after one hour if the switch is interrupted.

Each machine needs its own read-only deploy key at `/etc/comin/deploy-key` (root, mode 600):
`sudo install -d -m700 /etc/comin && sudo ssh-keygen -t ed25519 -N "" -C comin@$(hostname -s) -f /etc/comin/deploy-key && sudo cat /etc/comin/deploy-key.pub | gh repo deploy-key add - -R kothavade/nix-config -t comin@$(hostname -s)`

Manual escape hatches:

```sh
make switch   # the machine you're on, from the working tree
make eris     # evaluate here, build + activate on eris
make update   # bump flake inputs locally
```

The macOS profile includes `nixfmt`. Run `git config core.hooksPath .githooks` once per clone
to enable the tracked pre-commit hook. Run `nix fmt` to format the whole repository.

## Storyteller

Eris runs the server and eos the transcription worker, both from the `nix-native` branch of
[our fork](https://gitlab.com/kothavade/storyteller/-/tree/nix-native). Every day
`.github/workflows/update-storyteller.yml`

1. looks for a new official release upstream, merges it and updates the Nix hashes,
2. builds the server on ARM Linux and the worker on Apple silicon, and starts both in a NixOS test,
3. pushes the result to `nix-native`, and locks it here, which deploys it.

It stops at the first step that fails, and the machines stay on the version they have. GitHub
mails about it, and the error in the run says what broke. It merges rather than rebases because the
revisions in older `flake.lock`s have to stay on the branch. Where a conflict is only in upstream's
docs or GitLab CI, which don't affect the packages, it takes upstream's version.

Official releases are the tags like `web-v3.0.1`, planned for the 1st and 15th of each month. Betas,
nightlies and whatever else is on upstream's `main` are left out.

**To fix a conflict or a broken build**, commit `scripts/storyteller-fix.sh` and run the workflow
again. It runs in the fork's working tree after the merge, before the hashes are updated, and has to
leave no conflict markers: `git checkout --theirs FILE`, `sed`, or writing out a whole file. The
result becomes part of the branch, and the script is deleted once that is deployed. To try it first,
push it to a `ci/...` branch and run the workflow there, which merges and builds but publishes nothing:
`gh workflow run update-storyteller.yml --ref ci/NAME`.

**To go back to an older version**, turn off the workflow (`gh workflow disable
update-storyteller.yml`), then revert the "update Storyteller" commit. Before each new version
starts, eris copies the database to `/var/lib/storyteller/backups/before-update-DATE-BUILD.db`,
where BUILD is the start of the new version's store hash, and keeps the newest 10. If that version
migrated the database, stop `storyteller`, delete `storyteller.db-wal` and `-shm` in
`/var/lib/storyteller/data`, put the copy there as `storyteller.db`, owned by `storyteller`, and
start it again.

The workflow pushes with a deploy key that can write to the fork and nothing else, in the
`STORYTELLER_FORK_KEY` secret. Without it, the workflow only follows the branch. To make a new one,
run this on a Mac, then paste the key under Deploy keys on the page it opens, with write permissions:

```sh
bash -c 'k=$(mktemp -d)/key; ssh-keygen -qt ed25519 -N "" -C storyteller-sync -f $k && gh secret set STORYTELLER_FORK_KEY -R kothavade/nix-config < $k && pbcopy < $k.pub && open https://gitlab.com/kothavade/storyteller/-/settings/repository; rm -f $k'
```

## Claude Code on eris

`machines/eris/claude-remote-control.nix` keeps `claude remote-control` running as `ved` in
`~/claude`, so sessions on eris can be started from claude.ai or the Claude app. The account has
passwordless sudo, so those sessions can become root. The service stays off until you run
`claude-remote-setup` on eris (as `ved`, no sudo), which signs in, turns it on and says whether it is
running. eris's deploy report lists it as `ved/claude-remote-control.service`. After that it
starts at boot, restarts when it fails, and moves to newly deployed versions overnight. Only the
sign-in can't be automated: it lasts a few weeks (`claude auth status --text` shows the date), so
run the setup again before it ends. `systemctl --user stop claude-remote-control` turns it off
until the next boot.
