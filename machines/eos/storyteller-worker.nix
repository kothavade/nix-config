{ pkgs, user, ... }:
let
  home = "/Users/${user}";
  version = builtins.fromJSON (builtins.readFile ./estie-version.json);
  launcher = pkgs.writeShellApplication {
    name = "storyteller-worker";
    runtimeInputs = [
      pkgs.nodejs_24
      pkgs.ffmpeg
      pkgs.tailscale
    ];
    text = ''
      umask 077
      export HOME=${home}
      key="$HOME/.config/storyteller/worker-key"
      [ -s "$key" ] || exit 78
      ESTIE_API_KEY="$(cat "$key")"
      export ESTIE_API_KEY
      install="$HOME/Library/Application Support/estie/install/${version}"
      bin="$install/node_modules/.bin/estie"
      if [ ! -x "$bin" ]; then
        mkdir -p "$install"
        npm install --prefix "$install" --no-audit --no-fund --save-exact estie@${version}
      fi
      bind_ip="$(tailscale ip -4)"
      [ -n "$bind_ip" ] || exit 69
      exec "$bin" serve --host "$bind_ip" --port 8765 --device mlx
    '';
  };
in
{
  launchd.daemons.storyteller-worker.serviceConfig = {
    ProgramArguments = [ "${launcher}/bin/storyteller-worker" ];
    UserName = user;
    RunAtLoad = true;
    KeepAlive = true;
    ThrottleInterval = 30;
    StandardOutPath = "${home}/.config/storyteller/worker.log";
    StandardErrorPath = "${home}/.config/storyteller/worker.log";
  };
}
