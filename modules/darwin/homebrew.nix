# Shared by every Mac. Per-machine Homebrew packages live in machines/.
{ config, lib, ... }:
let
  cfg = config.homebrew;
in
{
  homebrew = {
    enable = true;
    greedyCasks = true;
    onActivation = {
      autoUpdate = true;
      upgrade = true;
      extraEnv = {
        NONINTERACTIVE = "1";
        SUDO_ASKPASS = "/usr/bin/false";
      };
      # Anything not listed here (or in the machine file) is uninstalled on switch.
      cleanup = "zap";
    };
    casks = [
      # Anomaly's tap. The full names are what taps and trusts it.
      "anomalyco/tap/hex"
      "anomalyco/tap/switchblade"
      "bitwarden"
      "claude"
      "claude-duet"
      "ghostty@tip"
      "helium-browser"
      "iina"
      "karabiner-elements"
      "obsidian"
      "rex-app"
      "zed"
      "zoom"
    ];
  };

  # Brew runs as the prefix owner and uses nested sudo for .pkg casks. Grant
  # passwordless root only while the bundle runs. The policy also expires if the
  # activation is killed before the trap can remove it.
  system.activationScripts.homebrew.text = lib.mkForce ''
    (
      if [ ! -x ${lib.escapeShellArg "${cfg.prefix}/bin/brew"} ]; then
        echo "Homebrew is not installed, skipping..." >&2
        exit 0
      fi

      umask 077
      policy_tmp=$(/usr/bin/mktemp /private/etc/sudoers.d/.nix-homebrew.XXXXXX)
      policy="/private/etc/sudoers.d/nix-homebrew-''${policy_tmp##*.}"
      trap '/bin/rm -f "$policy_tmp" "$policy"' EXIT
      trap 'exit 1' HUP INT TERM
      expiry=$(/bin/date -u -v+1H '+%Y%m%d%H%M%SZ')
      printf '%s ALL=(root) NOTAFTER=%s NOPASSWD: SETENV: ALL\n' ${lib.escapeShellArg cfg.user} "$expiry" > "$policy_tmp"
      /bin/chmod 0440 "$policy_tmp"
      /usr/sbin/visudo -q -c -f "$policy_tmp"
      /bin/mv "$policy_tmp" "$policy"
      umask 022

      echo "Updating Homebrew bundle..." >&2
      # nix-darwin prepends the user-owned Homebrew prefix to PATH.
      sudo() { /usr/bin/sudo "$@"; }
      ${cfg.onActivation.brewBundleCmd { onlyCheck = false; }}
    )
  '';
}
