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

Inputs are bumped weekly by CI (`.github/workflows/update-flake-lock.yml`), which commits to
`main` only if every machine still evaluates and comin's Darwin activation tests pass.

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

## Claude Code on eris

`machines/eris/claude-remote-control.nix` keeps `claude remote-control` running as `ved` in
`~/claude`, so sessions on eris can be started from claude.ai or the Claude app. The account has
passwordless sudo, so those sessions can become root. The service stays off until you run
`claude-remote-setup` on eris (as `ved`, no sudo), which signs in and turns it on. After that it
starts at boot, restarts when it fails, and moves to newly deployed versions overnight. Only the
sign-in can't be automated: it lasts a few weeks (`claude auth status --text` shows the date), so
run the setup again before it ends. `systemctl --user stop claude-remote-control` turns it off
until the next boot.
