# Keeps comin deploying without anyone watching.
#
# Stable plist: comin's upstream plist embeds store paths (binary, config, PATH), so any comin,
# nix or git bump changes it. nix-darwin then unloads the service mid-switch, which kills comin
# and the activation it is running, leaving a half-applied system and comin not loaded at all.
# A fixed launcher and /etc/comin symlinks keep the plist byte-identical across bumps.
#
# Watchdog: with a stable plist nothing restarts comin onto new code, and comin never retries a
# commit whose evaluation failed (e.g. a network blip), so every 10 minutes this (re)starts it
# when it isn't loaded, its code or config changed, or the last evaluation failed. It never
# interrupts a running activation.
{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  inherit (import "${inputs.comin}/nix/comin-config.nix" { inherit config lib pkgs; })
    cominConfigYaml
    ;
  label = "com.github.nlewo.comin";
  plist = "/Library/LaunchDaemons/${label}.plist";
  cominProfile = "/nix/var/nix/profiles/system-profiles/comin";
  nixEnv = lib.getExe' config.nix.package "nix-env";
  state = "/var/lib/comin/watchdog-started";
  launcherName = "Comin Deploy.app";
  helperDir = "/Library/PrivilegedHelperTools";
  launcherBundle = "${helperDir}/${launcherName}";
  launcherPath = "${launcherBundle}/Contents/MacOS/comin-launcher";
  launcherInfo = (pkgs.formats.plist { }).generate "comin-launcher-Info.plist" {
    CFBundleIdentifier = "${label}.deploy";
    CFBundleName = "Comin Deploy";
    CFBundleExecutable = "comin-launcher";
    CFBundlePackageType = "APPL";
    CFBundleVersion = "1";
    LSBackgroundOnly = true;
  };
  launcher = pkgs.stdenv.mkDerivation {
    name = "comin-launcher";
    dontUnpack = true;
    buildPhase = ''
      "$CC" -Wall -Wextra -Werror -o comin-launcher ${./comin-launcher.c}
    '';
    installPhase = ''
      bundle="$out/${launcherName}"
      mkdir -p "$bundle/Contents/MacOS"
      install -m 0555 comin-launcher "$bundle/Contents/MacOS/comin-launcher"
      install -m 0444 ${launcherInfo} "$bundle/Contents/Info.plist"
      /usr/bin/codesign --force --sign - "$bundle"
    '';
  };

  watchdog = pkgs.writeShellApplication {
    name = "comin-watchdog";
    runtimeInputs = [ pkgs.curl ];
    text = ''
      log() { echo "$(date '+%F %T') $*"; }
      current="$(readlink -f /etc/comin/env) $(readlink -f /etc/comin/config.yaml)"
      start() {
        log "$1; restarting comin"
        if /bin/launchctl print "system/${label}" >/dev/null 2>&1; then
          /bin/launchctl kickstart -k "system/${label}"
        else
          /bin/launchctl bootstrap system ${plist}
        fi
        echo "$current" >${state}
      }

      if /usr/bin/pgrep -qf 'darwin-system-[^ ]*/activate'; then
        exit 0
      fi
      if ! /bin/launchctl print "system/${label}" >/dev/null 2>&1; then
        start "comin is not loaded"
      elif [ "$(cat ${state} 2>/dev/null)" != "$current" ]; then
        start "comin code or config changed"
      elif curl -sf --max-time 10 http://127.0.0.1:${toString config.services.comin.exporter.port}/metrics \
        | grep -q '^comin_last_eval_failed 1'; then
        start "last evaluation failed"
      fi
    '';
  };
in
{
  services.comin.package = import ../../lib/comin-package.nix { inherit inputs pkgs; };
  services.comin.grpc.unix_socket_group = "admin";
  services.comin.retention = {
    deployment_boot_entry_capacity = 1;
    deployment_successful_capacity = 1;
    deployment_any_capacity = 1;
  };

  # Older running comin agents require this executable before they can activate the
  # fixed package above. User activation is already part of modern Darwin's activate.
  # Only add it when upstream does not provide one, preserving legacy behavior.
  system.systemBuilderCommands = ''
    if [ ! -e "$out/activate-user" ]; then
      ln -s ${pkgs.writeShellScript "activate-user-compat" "exit 0"} "$out/activate-user"
    fi
  '';

  environment.etc."comin/env".source = pkgs.buildEnv {
    name = "comin-env";
    paths = [
      config.services.comin.package
      config.nix.package
      pkgs.git
      pkgs.openssh
    ];
  };
  environment.etc."comin/config.yaml".source = cominConfigYaml;

  # Install once and keep the same signed bytes. A new build of this launcher
  # requires an explicit reinstall and a fresh App Management authorization.
  system.activationScripts.extraActivation.text = lib.mkBefore ''
    if [ ! -e ${lib.escapeShellArg launcherBundle} ]; then
      (
        /usr/bin/install -d -o root -g wheel -m 0755 ${helperDir}
        launcher_tmp=$(/usr/bin/mktemp -d ${helperDir}/.comin-launcher.XXXXXX)
        trap '/bin/rm -rf "$launcher_tmp"' EXIT
        /usr/bin/ditto ${lib.escapeShellArg "${launcher}/${launcherName}"} "$launcher_tmp/${launcherName}"
        /usr/sbin/chown -R root:wheel "$launcher_tmp/${launcherName}"
        /bin/mv -hn "$launcher_tmp/${launcherName}" ${lib.escapeShellArg launcherBundle}
      )
    fi
  '';

  system.activationScripts.postActivation.text = lib.mkAfter ''
    darwin_profile=${lib.escapeShellArg config.system.profile}
    comin_profile=${lib.escapeShellArg cominProfile}

    # nix-darwin boots from its own profile. Keep it in sync on Comin switches.
    if [[ "$(readlink -f "$comin_profile")" == "$systemConfig" ]]; then
      ${nixEnv} --profile "$darwin_profile" --set "$systemConfig"
      ${nixEnv} --profile "$comin_profile" --delete-generations old
    fi

    if [[ "$(readlink -f "$darwin_profile")" == "$systemConfig" ]]; then
      ${nixEnv} --profile "$darwin_profile" --delete-generations old
    fi
  '';

  launchd.daemons.comin = {
    command = lib.mkForce (lib.escapeShellArg launcherPath);
    serviceConfig.EnvironmentVariables.PATH = lib.mkForce "/etc/comin/env/bin";
  };

  launchd.daemons.comin-watchdog = {
    command = lib.getExe watchdog;
    serviceConfig = {
      StartInterval = 600;
      StandardOutPath = "/var/log/comin-watchdog.log";
      StandardErrorPath = "/var/log/comin-watchdog.log";
    };
  };
}
