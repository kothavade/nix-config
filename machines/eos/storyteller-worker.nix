{
  config,
  inputs,
  lib,
  pkgs,
  user,
  ...
}:
let
  host = "100.87.226.104";
  apiKeyFile = "/Users/${user}/.config/storyteller/worker-key";
in
{
  imports = [ inputs.storyteller.darwinModules.estie ];

  services.estie = {
    enable = true;
    inherit user;
    inherit host;
    port = 8765;
    device = "mlx";
    inherit apiKeyFile;
  };

  # Bind only after Tailscale has assigned eos's address. The MLX models live
  # under ~/Library/Application Support/ghost-story, which needs HOME=/Users/ved.
  launchd.daemons.estie = {
    script = lib.mkForce ''
      set -euo pipefail
      for _ in {1..60}; do
        bind_ip="$(${pkgs.tailscale}/bin/tailscale ip -4 2>/dev/null || true)"
        if [ "$bind_ip" = ${lib.escapeShellArg host} ]; then
          break
        fi
        sleep 2
      done
      if [ "''${bind_ip:-}" != ${lib.escapeShellArg host} ]; then
        echo "Tailscale IPv4 ${host} is not ready" >&2
        exit 69
      fi
      ESTIE_API_KEY=$(< ${lib.escapeShellArg apiKeyFile})
      export ESTIE_API_KEY
      exec ${config.services.estie.command}
    '';
    serviceConfig.ThrottleInterval = 30;
  };
}
