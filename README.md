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

Inputs are bumped weekly by CI (`.github/workflows/update-flake-lock.yml`), which commits to
`main` only if every machine still evaluates and comin's Darwin activation tests pass.

Darwin uses a local comin patch to support generations without the removed `activate-user`
script. The tests run real activation subprocesses against temporary fake generations,
including legacy activation and failure handling. A no-op `activate-user` compatibility
script lets older running comin agents deploy the patched package. Keep that compatibility
script until every Mac has upgraded; remove the patch once upstream handles its absence.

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
