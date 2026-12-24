# Streamable HTTP MCP for Peekaboo, reachable on the tailnet so Grok Bot can
# drive this Mac from routines and background turns (stdio only works locally).
# Peekaboo's built-in HTTP transport rejects standard MCP initialize, so this
# Aqua agent runs a loopback Streamable HTTP bridge in front of
# `peekaboo mcp --allow-foreground`.
# Peekaboo.app is the signed Bridge GUI host: it holds Screen Recording,
# Accessibility, and Event Synthesizing, and listens on bridge.sock.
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
  peekabooVersion = "4.11.1";
  peekabooApp = pkgs.stdenvNoCC.mkDerivation {
    pname = "peekaboo-app";
    version = peekabooVersion;
    src = pkgs.fetchurl {
      url = "https://github.com/openclaw/Peekaboo/releases/download/v4.11.1/Peekaboo-4.11.1.app.zip";
      sha256 = "01bb2b6c7ecec784c146a7b832f24549235c6aa05397e1e24205b882add697ee";
    };
    nativeBuildInputs = [ pkgs.unzip ];
    # The zip contains a single Peekaboo.app directory; stay at the unpack root.
    sourceRoot = ".";
    # Notarized Mach-O signatures break if Nix strips or rewrites the bundle.
    dontFixup = true;
    unpackPhase = ''
      runHook preUnpack
      unzip -q "$src"
      runHook postUnpack
    '';
    installPhase = ''
      runHook preInstall
      mkdir -p "$out/Applications"
      cp -a Peekaboo.app "$out/Applications/Peekaboo.app"
      test -f "$out/Applications/Peekaboo.app/Contents/Info.plist"
      runHook postInstall
    '';
  };
  installPeekabooApp = pkgs.writeShellApplication {
    name = "install-peekaboo-app";
    text = ''
      dest=/Applications/Peekaboo.app
      src=${lib.escapeShellArg "${peekabooApp}/Applications/Peekaboo.app"}
      version=${lib.escapeShellArg peekabooVersion}
      installed=""
      # TCC keys grants to a real /Applications/Peekaboo.app path, not a Nix symlink.
      if [ ! -L "$dest" ] && [ -f "$dest/Contents/Info.plist" ]; then
        installed=$(
          /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' \
            "$dest/Contents/Info.plist" 2>/dev/null || true
        )
      fi
      if [ "$installed" != "$version" ]; then
        /bin/rm -rf "$dest"
        /usr/bin/ditto "$src" "$dest"
        /usr/sbin/chown -R root:admin "$dest"
        /bin/chmod -R a+rX "$dest"
      fi
      if [ -e "$dest" ]; then
        /usr/bin/xattr -dr com.apple.quarantine "$dest" 2>/dev/null || true
      fi
    '';
  };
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
  # Copy the notarized bundle into /Applications as a real directory. A Nix
  # store symlink would change on rebuilds and drop TCC grants.
  system.activationScripts.postActivation.text = lib.mkAfter ''
    ${installPeekabooApp}/bin/install-peekaboo-app
  '';

  # Aqua + Interactive so Peekaboo.app starts in ved's GUI session and hosts
  # ~/Library/Application Support/Peekaboo/bridge.sock.
  launchd.user.agents.peekaboo-app = {
    serviceConfig = {
      ProgramArguments = [
        "/usr/bin/open"
        "-g"
        "-a"
        "/Applications/Peekaboo.app"
      ];
      RunAtLoad = true;
      LimitLoadToSessionType = "Aqua";
      ProcessType = "Interactive";
    };
  };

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
        PEEKABOO_BRIDGE_SOCKET = "${home}/Library/Application Support/Peekaboo/bridge.sock";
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
