{
  inputs,
  pkgs,
  ...
}:
let
  base = "/var/lib/storyteller";
  dataDir = "${base}/data";
  secretKeyFile = "${base}/secret-key";
  ghostStoryKeyFile = "${base}/ghost-story-key";
  migrate = pkgs.writeShellApplication {
    name = "storyteller-migrate-native";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.sqlite
      pkgs.systemd
    ];
    text = builtins.readFile ./storyteller-migrate.sh;
  };
in
{
  imports = [ inputs.storyteller.nixosModules.storyteller ];

  services.storyteller = {
    enable = true;
    inherit dataDir;
    host = "127.0.0.1";
    port = 8001;
    readiumPort = 8002;
    inherit secretKeyFile;
    settings = {
      aligner = "ctc";
      ctcEngine = "ctc-server";
      ctcServerUrl = "http://100.87.226.104:8765";
      ctcServerApiKey_file = ghostStoryKeyFile;
    };
  };

  systemd.services.storyteller-state = {
    description = "Prepare Storyteller private state";
    wantedBy = [ "multi-user.target" ];
    before = [
      "storyteller-migrate.service"
      "storyteller.service"
    ];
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
      # The native service user has to traverse the parent to reach dataDir
      # and the CTC API key. Keep the directory unlistable to other users.
      install -d ${base}
      chown root:storyteller ${base}
      chmod 0750 ${base}
      install -d ${dataDir}
      chown storyteller:storyteller ${dataDir}
      chmod 0750 ${dataDir}
      if [ -d ${dataDir} ]; then
        chown -R storyteller:storyteller ${dataDir}
      fi
      if [ ! -s ${secretKeyFile} ]; then
        openssl rand -base64 48 > ${secretKeyFile}.tmp
        mv ${secretKeyFile}.tmp ${secretKeyFile}
      fi
      # systemd LoadCredential reads the secret as root.
      chown root:root ${secretKeyFile}
      chmod 0400 ${secretKeyFile}
      test -s ${ghostStoryKeyFile}
      chown storyteller:storyteller ${ghostStoryKeyFile}
      chmod 0400 ${ghostStoryKeyFile}
    '';
  };

  systemd.services.storyteller-migrate = {
    description = "Rewrite Storyteller container paths for the native server";
    wantedBy = [ "multi-user.target" ];
    requires = [ "storyteller-state.service" ];
    after = [
      "storyteller-state.service"
      "podman-storyteller.service"
    ];
    before = [ "storyteller.service" ];
    # Stop a leftover container from the previous generation before touching SQLite.
    conflicts = [ "podman-storyteller.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${migrate}/bin/storyteller-migrate-native";
    };
  };

  systemd.services.storyteller = {
    requires = [
      "storyteller-state.service"
      "storyteller-migrate.service"
    ];
    after = [
      "storyteller-state.service"
      "storyteller-migrate.service"
    ];
  };

  # Serve HTTPS on the tailnet only; Storyteller still authenticates all clients.
  systemd.services.storyteller-serve = {
    description = "Serve Storyteller privately on Tailscale";
    wantedBy = [ "multi-user.target" ];
    wants = [
      "tailscaled.service"
      "storyteller.service"
    ];
    after = [
      "tailscaled.service"
      "tailscaled-autoconnect.service"
      "storyteller.service"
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
