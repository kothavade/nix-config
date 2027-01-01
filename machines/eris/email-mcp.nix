# iCloud Mail for Claude: an IMAP/SMTP MCP server, reached as a custom connector at
# https://mail-mcp.kothavade.com/mcp.
#
# The server itself has no login. It listens on loopback only, and the sole way in from outside is
# the Cloudflare Tunnel in storyteller.nix, behind a Cloudflare Access application whose Managed
# OAuth signs Claude in. The service stays off until `sudo email-mcp-setup` has stored the
# iCloud credentials, and never starts while the public hostname answers without Access.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  email-mcp = pkgs.callPackage ./email-mcp-package.nix { };
  hostname = "mail-mcp.kothavade.com";
  port = 8090;
  base = "/var/lib/email-mcp";
  # Address and app-specific password; written on the host, never stored in git.
  envFile = "${base}/icloud.env";
  settings = {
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

  # The sandbox has no access to the host's resolver.
  resolvConf = pkgs.writeText "resolv.conf" (
    lib.concatMapStrings (ip: "nameserver ${ip}\n") config.networking.nameservers
  );

  # Access answers signed-out requests with 401 at Cloudflare's edge, whether or not this server
  # is up. The server never sends 401 itself, so any other status means Access is not in front.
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
      exit 1
    '';
  };

  setup = pkgs.writeShellApplication {
    name = "email-mcp-setup";
    runtimeInputs = [
      pkgs.coreutils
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

      echo "Testing the sign-in..."
      systemd-run --quiet --pipe --wait --collect \
        --property=DynamicUser=yes --property=EnvironmentFile=${envFile} \
        ${lib.concatStringsSep " " (lib.mapAttrsToList (n: v: "--setenv=${n}=${v}") settings)} \
        ${lib.getExe email-mcp} test

      echo "Starting the mail server..."
      systemctl restart email-mcp.service
      systemctl is-active email-mcp.service
    '';
  };
in
{
  environment.systemPackages = [ setup ];

  users.users.email-mcp = {
    isSystemUser = true;
    group = "email-mcp";
  };
  users.groups.email-mcp = { };

  # Scheduled mail, and an audit log of every change made to the mailbox.
  systemd.tmpfiles.rules = [
    "d ${base} 0700 root root -"
    "d ${base}/state 0700 email-mcp email-mcp -"
    "d ${base}/data 0700 email-mcp email-mcp -"
    # The container wrote them as uid 1000.
    "Z ${base}/state - email-mcp email-mcp -"
    "Z ${base}/data - email-mcp email-mcp -"
  ];

  # Runs before every start of the server, including automatic restarts. It is a unit of its own
  # because the server's can't connect to Cloudflare.
  systemd.services.email-mcp-gate = {
    description = "Check that Cloudflare Access protects ${hostname}";
    serviceConfig = {
      Type = "oneshot";
      ExecStart = lib.getExe gate;
      DynamicUser = true;
    };
  };

  systemd.services.email-mcp = {
    description = "iCloud Mail for Claude (MCP server)";
    wantedBy = [ "multi-user.target" ];
    wants = [ "network-online.target" ];
    requires = [ "email-mcp-gate.service" ];
    after = [
      "network-online.target"
      "email-mcp-gate.service"
    ];
    unitConfig.ConditionPathExists = envFile;
    # Tries again after the gate has stopped it. Does nothing while the server runs.
    startAt = "*:0/5";

    environment = settings // {
      SSL_CERT_FILE = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
      XDG_STATE_HOME = "/state";
      XDG_DATA_HOME = "/data";
      XDG_CACHE_HOME = "/tmp";
    };

    # Of the host's files, the server sees its own packages and the paths below, nothing else. There
    # is no shell in there either.
    confinement = {
      enable = true;
      binSh = null;
      packages = [ pkgs.cacert ];
    };

    serviceConfig = {
      Type = "exec";
      ExecStart = lib.concatStringsSep " " [
        (lib.getExe email-mcp)
        "http"
        "--host 127.0.0.1"
        "--port ${toString port}"
        "--allowed-hosts ${hostname},127.0.0.1,localhost"
      ];
      Restart = "always";
      RestartSec = "30s";

      User = "email-mcp";
      Group = "email-mcp";
      # Read by systemd, so the file itself stays root's.
      EnvironmentFile = envFile;
      UMask = "0077";
      BindPaths = [
        "${base}/state:/state/email-mcp"
        "${base}/data:/data/email-mcp"
      ];
      BindReadOnlyPaths = [ "${resolvConf}:/etc/resolv.conf" ];

      # Connections only to Apple, which has all of 17.0.0.0/8, and to the DNS servers. If mail
      # stops with timeouts, check that imap.mail.me.com and smtp.mail.me.com are still in there.
      IPAddressDeny = "any";
      IPAddressAllow = [
        "localhost"
        "17.0.0.0/8"
      ]
      ++ config.networking.nameservers;
      SocketBindDeny = "any";
      SocketBindAllow = "ipv4:tcp:${toString port}";
      RestrictAddressFamilies = [
        "AF_INET"
        "AF_NETLINK"
      ];

      # MemoryDenyWriteExecute is left out for V8's JIT compiler.
      CapabilityBoundingSet = "";
      LockPersonality = true;
      NoNewPrivileges = true;
      PrivateIPC = true;
      ProcSubset = "pid";
      ProtectClock = true;
      ProtectHostname = true;
      ProtectKernelLogs = true;
      ProtectProc = "invisible";
      RestrictNamespaces = true;
      RestrictRealtime = true;
      RestrictSUIDSGID = true;
      SystemCallArchitectures = "native";
      SystemCallErrorNumber = "EPERM";
      SystemCallFilter = [
        "@system-service"
        "~@privileged @resources"
      ];
    };
  };
}
