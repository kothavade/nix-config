{ pkgs, ... }:
let
  base = "/var/lib/storyteller";
  image = "registry.gitlab.com/storyteller-platform/storyteller@${builtins.fromJSON (builtins.readFile ./storyteller-image.json)}";
  settings = pkgs.writeText "storyteller.json" (
    builtins.toJSON {
      aligner = "ctc";
      ctcEngine = "ctc-server";
      ctcServerUrl = "http://100.87.226.104:8765";
      ctcServerApiKey_file = "/run/secrets/ghost-story-key";
    }
  );
in
{
  virtualisation.podman.enable = true;
  virtualisation.oci-containers = {
    backend = "podman";
    containers.storyteller = {
      inherit image;
      ports = [ "127.0.0.1:8001:8001" ];
      volumes = [
        "${base}/data:/data"
        "${base}/secret-key:/run/secrets/storyteller-key:ro"
        "${base}/ghost-story-key:/run/secrets/ghost-story-key:ro"
        "${settings}:/run/storyteller.json:ro"
      ];
      environment = {
        STORYTELLER_CONFIG = "/run/storyteller.json";
        STORYTELLER_SECRET_KEY_FILE = "/run/secrets/storyteller-key";
      };
    };
  };
  # Serve HTTPS on the tailnet only; Storyteller still authenticates all clients.
  systemd.services.storyteller-serve = {
    description = "Serve Storyteller privately on Tailscale";
    wantedBy = [ "multi-user.target" ];
    wants = [
      "tailscaled.service"
      "podman-storyteller.service"
    ];
    after = [
      "tailscaled.service"
      "tailscaled-autoconnect.service"
      "podman-storyteller.service"
    ];
    # The daemon can be active before it has loaded its tailnet state.
    script = ''
      for attempt in {1..12}; do
        if ${pkgs.tailscale}/bin/tailscale serve --bg --https=443 http://127.0.0.1:8001; then
          exit 0
        fi
        sleep 2
      done
      exit 1
    '';
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStop = "${pkgs.tailscale}/bin/tailscale serve --https=443 off";
      Restart = "on-failure";
      RestartSec = "10s";
      TimeoutStartSec = "30s";
    };
  };
  systemd.services.storyteller-state = {
    description = "Prepare Storyteller private state";
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    path = [
      pkgs.coreutils
      pkgs.openssl
    ];
    script = ''
      umask 077
      install -d -m 0700 ${base}
      install -d -m 0700 -o 1000 -g 1000 ${base}/data
      if [ ! -s ${base}/secret-key ]; then
        openssl rand -base64 48 > ${base}/secret-key.tmp
        chown 1000:1000 ${base}/secret-key.tmp
        mv ${base}/secret-key.tmp ${base}/secret-key
      fi
      test -s ${base}/ghost-story-key
      chown 1000:1000 ${base}/ghost-story-key
      chmod 0400 ${base}/ghost-story-key
    '';
  };
  systemd.services.podman-storyteller = {
    requires = [ "storyteller-state.service" ];
    after = [ "storyteller-state.service" ];
  };
  # Token lives in the EnvironmentFile on the host; it is never stored in git.
  systemd.services.cloudflared-state = {
    description = "Prepare Cloudflare Tunnel private state";
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    path = [ pkgs.coreutils ];
    script = ''
      umask 077
      install -d -m 0700 -o root -g root /var/lib/cloudflared
    '';
  };
  systemd.services.cloudflared-storyteller = {
    description = "Cloudflare Tunnel for books.kothavade.com (Storyteller)";
    wantedBy = [ "multi-user.target" ];
    requires = [ "cloudflared-state.service" ];
    after = [
      "network-online.target"
      "cloudflared-state.service"
    ];
    wants = [ "network-online.target" ];
    serviceConfig = {
      ExecStart = "${pkgs.cloudflared}/bin/cloudflared tunnel --no-autoupdate run";
      EnvironmentFile = "/var/lib/cloudflared/eris-storyteller.env";
      Restart = "always";
      RestartSec = "5s";
      NoNewPrivileges = true;
    };
  };
}
