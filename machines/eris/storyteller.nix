{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  base = "/var/lib/storyteller";
  dataDir = "${base}/data";
  secretKeyFile = "${base}/secret-key";
  ghostStoryKeyFile = "${base}/ghost-story-key";
  # The store hash of the server, to back up the database once per version.
  build = lib.substring 0 8 (baseNameOf (toString config.services.storyteller.package));
in
{
  imports = [ inputs.storyteller.nixosModules.storyteller ];

  services.storyteller = {
    enable = true;
    # Where the container had its volume. The database stores absolute paths, and the library
    # watcher's snapshots contain them too, so the service keeps seeing its data here (BindPaths
    # below) instead of having them rewritten. /data on the host itself stays empty.
    dataDir = "/data";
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
    # The version that Storyteller shows and picks its changelog by, which its images get from the
    # release tag. Without it, it calls itself 2.14. The daily update writes this file.
    environment.CI_COMMIT_TAG = lib.fileContents ./storyteller-version;
  };
  systemd.services.storyteller = {
    requires = [ "storyteller-state.service" ];
    after = [ "storyteller-state.service" ];
    serviceConfig.BindPaths = "${dataDir}:/data";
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
      pkgs.sqlite
    ];
    script = ''
      umask 077
      # The service user has to get through here to reach its data and the CTC API key.
      install -d -m 0750 -o root -g storyteller ${base}
      if [ ! -d ${dataDir} ]; then
        install -d -m 0750 -o storyteller -g storyteller ${dataDir}
      fi

      # Taking over from the container, which ran as uid 1000. `chown -R` changes the directory
      # itself last, so this runs again if it gets interrupted. To go back to the container, deploy
      # it again and run `chown -R 1000:1000 ${dataDir}`.
      if [ "$(stat -c %U ${dataDir})" != storyteller ]; then
        if [ -s ${dataDir}/storyteller.db ]; then
          backup=${base}/backups/before-native-$(date +%Y%m%d-%H%M%S).db
          install -d -m 0700 ${base}/backups
          sqlite3 -bail ${dataDir}/storyteller.db ".backup '$backup'"
          echo "Backed up the database to $backup"
        fi
        chown -R storyteller:storyteller ${dataDir}
      fi

      # A new version can migrate the database when it starts, which older ones can't undo. The
      # version is part of this script, so a deploy that changes it stops the server and runs this.
      if [ -s ${dataDir}/storyteller.db ] && ! ls ${base}/backups/before-update-*-${build}.db >/dev/null 2>&1; then
        backup=${base}/backups/before-update-$(date +%Y%m%d-%H%M%S)-${build}.db
        install -d -m 0700 ${base}/backups
        sqlite3 -bail ${dataDir}/storyteller.db ".backup '$backup.tmp'"
        mv "$backup.tmp" "$backup"
        echo "Backed up the database to $backup"
        # Keep the newest 10. The names sort by date.
        printf '%s\n' ${base}/backups/before-update-*.db | head -n -10 | xargs -r rm --
      fi

      if [ ! -s ${secretKeyFile} ]; then
        openssl rand -base64 48 > ${secretKeyFile}.tmp
        mv ${secretKeyFile}.tmp ${secretKeyFile}
      fi
      # systemd passes the secret key on, but the server reads the CTC API key itself.
      test -s ${ghostStoryKeyFile}
      chown storyteller:storyteller ${ghostStoryKeyFile}
      chmod 0400 ${ghostStoryKeyFile}
    '';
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
