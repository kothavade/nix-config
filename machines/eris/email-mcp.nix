# iCloud Mail for Claude: an IMAP/SMTP MCP server, reached as a custom connector at
# https://mail-mcp.kothavade.com/mcp.
#
# The server itself has no login. It listens on loopback only, and the sole way in from outside is
# the Cloudflare Tunnel in storyteller.nix, behind a Cloudflare Access application whose Managed
# OAuth signs Claude in. The service stays off until `sudo email-mcp-setup` has stored the
# iCloud credentials, and never starts while the public hostname answers without Access.
{ lib, pkgs, ... }:
let
  hostname = "mail-mcp.kothavade.com";
  port = 8090;
  base = "/var/lib/email-mcp";
  # Address and app-specific password; written on the host, never stored in git.
  envFile = "${base}/icloud.env";
  version = "0.6.0";
  digest = "sha256:8fd424a30ca7f4cbad0bba4ae64fc4554223aa3e3e77ac0520c6f50798205385";

  # Access answers signed-out requests with 401 at Cloudflare's edge, whether or not this server
  # is up. The server never sends 401 itself, so any other status means Access is not in front.
  # Exit 1 makes systemd skip the start; 255 (no answer at all) counts as a failure and retries.
  gate = pkgs.writeShellApplication {
    name = "email-mcp-gate";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.curl
    ];
    text = ''
      url=https://${hostname}/mcp
      rc=0
      for _ in {1..5}; do
        rc=0
        status=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "$url") || rc=$?
        if [ "$rc" = 0 ]; then
          if [ "$status" = 401 ]; then
            exit 0
          fi
          echo "$url answered $status instead of Cloudflare Access's 401; not serving mail." >&2
          echo "Check that its Access application exists and has Managed OAuth turned on." >&2
          exit 1
        fi
        sleep 3
      done
      # curl exit 6: the name does not resolve. A resolver that looked the name up before its
      # record existed keeps that miss for up to the zone's negative TTL (30 minutes on Cloudflare).
      if [ "$rc" = 6 ]; then
        echo "${hostname} does not resolve on this host; a new DNS record can take up to 30 minutes past a cached miss." >&2
      else
        echo "$url did not answer (curl exit $rc); check its route on the Cloudflare Tunnel." >&2
      fi
      exit 255
    '';
  };

  setup = pkgs.writeShellApplication {
    name = "email-mcp-setup";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.podman
      pkgs.systemd
    ];
    text = ''
      if [ "$(id -u)" != 0 ]; then
        echo "Run this with sudo." >&2
        exit 1
      fi
      ${lib.getExe gate}

      read -rp "iCloud Mail address: " address
      if ! [[ "$address" =~ ^[^[:space:]@]+@[^[:space:]@]+$ ]]; then
        echo "That is not an email address." >&2
        exit 1
      fi
      read -rsp "App-specific password (hidden): " password
      echo
      # Also keeps the Apple Account password itself from being stored by mistake.
      if ! [[ "$password" =~ ^[a-z]{4}(-[a-z]{4}){3}$ ]]; then
        echo "Expected an app-specific password like xxxx-xxxx-xxxx-xxxx." >&2
        exit 1
      fi

      umask 077
      tmp=$(mktemp ${envFile}.XXXXXX)
      trap 'rm -f "$tmp"' EXIT
      printf 'MCP_EMAIL_ADDRESS=%s\nMCP_EMAIL_PASSWORD=%s\n' "$address" "$password" >"$tmp"
      mv "$tmp" ${envFile}

      echo "Starting the mail server (the first start downloads it)..."
      systemctl restart podman-email-mcp.service
      systemctl is-active podman-email-mcp.service
      podman exec email-mcp node dist/main.js test
    '';
  };
in
{
  environment.systemPackages = [ setup ];

  # The container runs as its image's unprivileged user, uid 1000.
  systemd.tmpfiles.rules = [
    "d ${base} 0700 root root -"
    "d ${base}/state 0700 1000 1000 -"
    "d ${base}/data 0700 1000 1000 -"
  ];

  virtualisation.oci-containers.containers.email-mcp = {
    image = "ghcr.io/codefuturist/email-mcp:${version}@${digest}";
    # Host networking with a loopback bind keeps the server away from the other containers, which
    # could reach it over a shared bridge.
    networks = [ "host" ];
    cmd = [
      "http"
      "--host"
      "127.0.0.1"
      "--port"
      (toString port)
      "--allowed-hosts"
      "${hostname},127.0.0.1,localhost"
    ];
    environmentFiles = [ envFile ];
    environment = {
      MCP_EMAIL_ACCOUNT_NAME = "icloud";
      MCP_EMAIL_IMAP_HOST = "imap.mail.me.com";
      MCP_EMAIL_SMTP_HOST = "smtp.mail.me.com";
      MCP_EMAIL_SMTP_PORT = "587";
      MCP_EMAIL_SMTP_TLS = "false";
      MCP_EMAIL_SMTP_STARTTLS = "true";
      # Read live from iCloud rather than mirroring the mailbox, unencrypted, to this disk.
      MCP_EMAIL_CACHE_ENABLED = "false";
      # iCloud does not keep its own copy of mail sent over SMTP.
      MCP_EMAIL_SEND_SAVE_TO_SENT = "true";
    };
    # Scheduled mail, and an audit log of every change made to the mailbox.
    volumes = [
      "${base}/state:/home/node/.local/state/email-mcp"
      "${base}/data:/home/node/.local/share/email-mcp"
    ];
    extraOptions = [
      "--read-only"
      "--cap-drop=all"
      "--security-opt=no-new-privileges"
    ];
  };

  systemd.services.podman-email-mcp = {
    unitConfig.ConditionPathExists = envFile;
    serviceConfig = {
      ExecCondition = lib.getExe gate;
      RestartSec = "30s";
    };
  };
}
