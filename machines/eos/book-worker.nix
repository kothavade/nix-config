{ config, lib, pkgs, user, ... }:
let
  home = "/Users/${user}";
  skipIfSuppressed = lib.optionalString config.local.eosNativeBookWorker.enable ''
    [[ ! -f ${lib.escapeShellArg "${home}/.local/share/book-worker-native/suppress-legacy"} ]] || exit 0
  '';
  start = pkgs.writeShellApplication {
    name = "start-book-worker";
    runtimeInputs = [
      pkgs.colima
      pkgs.docker-client
      pkgs.docker-compose
    ];
    text = ''
      ${skipIfSuppressed}
      umask 077
      export HOME=${home}
      export COLIMA_HOME="$HOME/.colima"
      export DOCKER_HOST="unix://$COLIMA_HOME/book-worker/docker.sock"
      if ! docker info >/dev/null 2>&1; then
        colima start --profile book-worker --vm-type vz --mount-type virtiofs \
          --cpu 2 --memory 4 --disk 24 --runtime docker --activate=false
      fi
      ${skipIfSuppressed}
      # Keep the Chaptarr container and configuration, but stop any previous deployment.
      docker-compose -f ${./book-worker-compose.yaml} --profile chaptarr stop chaptarr
      ${skipIfSuppressed}
      exec docker-compose -f ${./book-worker-compose.yaml} up -d
    '';
  };
in
{
  launchd.daemons.eos-book-worker = {
    serviceConfig = {
      UserName = user;
      RunAtLoad = true;
      StartInterval = 180;
      ProgramArguments = [ "${start}/bin/start-book-worker" ];
      StandardOutPath = "${home}/.config/book-worker/start.log";
      StandardErrorPath = "${home}/.config/book-worker/start.log";
    };
  };
}
