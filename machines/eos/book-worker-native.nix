{
  lib,
  pkgs,
  user,
  ...
}:
let
  home = "/Users/${user}";
  state = "${home}/.local/share/book-worker-native";
  qbt = pkgs.qbittorrent.override {
    guiSupport = false;
    trackerSearch = false;
  };
  mousehole = pkgs.callPackage ./mousehole-native.nix { };
  startQbt = pkgs.writeShellApplication {
    name = "start-eos-native-qbittorrent";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gawk
      pkgs.gnugrep
    ];
    text = ''
      umask 077
      export HOME=${lib.escapeShellArg home}
      state=${lib.escapeShellArg state}
      # Require an existing profile with the Web UI explicitly on loopback.
      conf="$state/qbittorrent/qBittorrent/config/qBittorrent.ini"
      test -s "$conf" && test -r "$conf"
      grep -Fxq 'Address=127.0.0.1' "$conf"
      # Bind the peer socket only to eos's private LAN IPv4 on en0, never
      # wildcard, global IPv6, or the Tailscale interface. Re-read DHCP on a
      # service restart; fail closed if eos is off its expected LAN.
      lan=$(/sbin/ifconfig en0 | awk '$1 == "inet" && $2 ~ /^192[.]168[.]68[.][0-9]{1,3}$/ { print $2; exit }')
      if [[ -z "$lan" ]]; then
        echo "No private IPv4 on the expected eos LAN" >&2
        exit 1
      fi
      tmp=$(mktemp "$conf.native.XXXXXX")
      trap 'rm -f "$tmp"' EXIT
      awk -v ip="$lan" '
        /^\[BitTorrent\]$/ {
          print
          printf "Session\\Interface=en0\nSession\\InterfaceName=en0\nSession\\InterfaceAddress=%s\n", ip
          wrote=1
          next
        }
        /^Session\\Interface(Name|Address)?=/ { next }
        { print }
        END { if (!wrote) exit 1 }
      ' "$conf" > "$tmp"
      mv -f "$tmp" "$conf"
      trap - EXIT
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
      test -s "$MOUSEHOLE_AUTH_PASSWORD_FILE"
      exec ${lib.getExe mousehole}
    '';
  };
  common = {
    UserName = user;
    KeepAlive = true;
    ThrottleInterval = 30;
  };
in
{
  # `command` waits for the Nix store to be mounted. With ProgramArguments, launchd looks for the
  # program too early after a restart and gives up on it.
  launchd.daemons.eos-native-qbittorrent = {
    command = "${startQbt}/bin/start-eos-native-qbittorrent";
    serviceConfig = common // {
      StandardOutPath = "${state}/qbittorrent.log";
      StandardErrorPath = "${state}/qbittorrent.log";
      ExitTimeOut = 300;
    };
  };
  launchd.daemons.eos-native-mousehole = {
    command = "${startMousehole}/bin/start-eos-native-mousehole";
    serviceConfig = common // {
      StandardOutPath = "${state}/mousehole.log";
      StandardErrorPath = "${state}/mousehole.log";
    };
  };
}
