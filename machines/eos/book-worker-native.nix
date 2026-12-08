{ config, lib, pkgs, user, ... }:
let
  cfg = config.local.eosNativeBookWorker;
  home = "/Users/${user}";
  state = "${home}/.local/share/book-worker-native";
  qbt = pkgs.qbittorrent.override {
    guiSupport = false;
    trackerSearch = false;
  };
  mousehole = pkgs.callPackage ./mousehole-native.nix { };
  startQbt = pkgs.writeShellApplication {
    name = "start-eos-native-qbittorrent";
    text = ''
      umask 077
      export HOME=${lib.escapeShellArg home}
      state=${lib.escapeShellArg state}
      # Never initialize an empty replacement if the profile wasn't migrated.
      test -f "$state/qbittorrent-ready"
      test -f "$state/mousehole/ready"
      test -s "$state/mousehole/webui-password"
      # Require the migrated profile's explicit loopback Web UI setting.
      conf="$state/qbittorrent/qBittorrent/config/qBittorrent.ini"
      test -r "$conf"
      grep -Fxq 'Address=127.0.0.1' "$conf"
      exec ${lib.getExe qbt} --confirm-legal-notice --webui-port=8080 --profile="$state/qbittorrent"
    '';
  };
  startMousehole = pkgs.writeShellApplication {
    name = "start-eos-native-mousehole";
    text = ''
      umask 077
      export HOME=${lib.escapeShellArg home}
      export MOUSEHOLE_STATE_DIR_PATH=${lib.escapeShellArg "${state}/mousehole"}
      export MOUSEHOLE_AUTH_PASSWORD_FILE="$MOUSEHOLE_STATE_DIR_PATH/webui-password"
      export MOUSEHOLE_ALLOWED_HOSTS=127.0.0.1,localhost
      export MOUSEHOLE_PORT=39842
      test -f "$MOUSEHOLE_STATE_DIR_PATH/ready"
      test -s "$MOUSEHOLE_AUTH_PASSWORD_FILE"
      exec ${lib.getExe mousehole}
    '';
  };
  common = {
    UserName = user;
    RunAtLoad = true;
    KeepAlive = { SuccessfulExit = false; };
    ThrottleInterval = 30;
  };
in
{
  options.local.eosNativeBookWorker = {
    enable = lib.mkEnableOption "the staged native eos qBittorrent service instead of the Docker book worker";
  };
  config = lib.mkIf cfg.enable {
    launchd.daemons.eos-native-qbittorrent.serviceConfig = common // {
      ProgramArguments = [ "${startQbt}/bin/start-eos-native-qbittorrent" ];
      StandardOutPath = "${state}/qbittorrent.log";
      StandardErrorPath = "${state}/qbittorrent.log";
      ExitTimeOut = 300;
    };
    launchd.daemons.eos-native-mousehole = {
      serviceConfig = common // {
        ProgramArguments = [ "${startMousehole}/bin/start-eos-native-mousehole" ];
        StandardOutPath = "${state}/mousehole.log";
        StandardErrorPath = "${state}/mousehole.log";
      };
    };
  };
}
