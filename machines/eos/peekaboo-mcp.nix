# Streamable HTTP MCP for Peekaboo, reachable on the tailnet so Grok Bot can
# drive this Mac from routines and background turns (stdio only works locally).
# Peekaboo's built-in HTTP transport rejects standard MCP initialize, so this
# Aqua agent runs a loopback Streamable HTTP bridge in front of
# `peekaboo mcp --allow-foreground`.
{
  lib,
  pkgs,
  user,
  ...
}:
let
  home = "/Users/${user}";
  state = "${home}/.peekaboo";
  httpPort = 8767;
  bridge = pkgs.writers.writePython3Bin "peekaboo-mcp-http" { } (
    builtins.readFile ./peekaboo-mcp-http.py
  );
  startPeekaboo = pkgs.writeShellApplication {
    name = "start-peekaboo-mcp";
    # Absolute macOS paths: GNU chmod from coreutils does not support -N.
    text = ''
      umask 077
      export HOME=${lib.escapeShellArg home}
      state=${lib.escapeShellArg state}
      token="$state/mcp-http-token"
      /bin/mkdir -p "$state"
      /bin/chmod 700 "$state"
      # Keep the token directory free of ACLs or xattrs.
      /bin/chmod -N "$state" 2>/dev/null || true
      /usr/bin/xattr -c "$state" 2>/dev/null || true
      if [ ! -e "$token" ]; then
        tmp="$token.tmp"
        # 48 random bytes, URL-safe Base64, matching Peekaboo's token file format.
        /usr/bin/openssl rand -base64 48 | /usr/bin/tr '+/' '-_' | /usr/bin/tr -d '=\n' > "$tmp"
        printf '\n' >> "$tmp"
        /bin/chmod 600 "$tmp"
        /bin/chmod -N "$tmp" 2>/dev/null || true
        /usr/bin/xattr -c "$tmp" 2>/dev/null || true
        /bin/mv "$tmp" "$token"
      fi
      test -s "$token"
      exec ${bridge}/bin/peekaboo-mcp-http
    '';
  };
  serve = pkgs.writeShellApplication {
    name = "serve-peekaboo-mcp";
    runtimeInputs = [ pkgs.tailscale ];
    text = ''
      # The daemon can be active before it has loaded its tailnet state.
      for _ in {1..12}; do
        if tailscale serve --bg --https=443 http://127.0.0.1:${toString httpPort}; then
          exit 0
        fi
        sleep 2
      done
      exit 1
    '';
  };
in
{
  # Aqua + Interactive so spawned Peekaboo children inherit WindowServer,
  # Accessibility, and Screen Recording. Port 8080 is already qBittorrent.
  # Log under Library/Logs: launchd opens StandardOutPath before the job
  # starts, and ~/.peekaboo may not exist yet on first boot.
  launchd.user.agents.peekaboo-mcp = {
    serviceConfig = {
      ProgramArguments = [ "${startPeekaboo}/bin/start-peekaboo-mcp" ];
      RunAtLoad = true;
      KeepAlive = true;
      ThrottleInterval = 30;
      ProcessType = "Interactive";
      LimitLoadToSessionType = "Aqua";
      StandardOutPath = "${home}/Library/Logs/peekaboo-mcp-http.log";
      StandardErrorPath = "${home}/Library/Logs/peekaboo-mcp-http.log";
      EnvironmentVariables = {
        HOME = home;
        PEEKABOO_AX_MAX_DEPTH = "18";
        PEEKABOO_AX_MAX_ELEMENTS = "200";
      };
    };
  };

  # eos does not already Serve HTTPS on 443. Clients use
  # https://eos.chimaera-scylla.ts.net/mcp with the bearer token from
  # ~/.peekaboo/mcp-http-token.
  launchd.daemons.peekaboo-mcp-serve.serviceConfig = {
    ProgramArguments = [ "${serve}/bin/serve-peekaboo-mcp" ];
    RunAtLoad = true;
    KeepAlive = {
      SuccessfulExit = false;
    };
    ThrottleInterval = 30;
    StandardOutPath = "/var/log/peekaboo-mcp-serve.log";
    StandardErrorPath = "/var/log/peekaboo-mcp-serve.log";
  };
}
