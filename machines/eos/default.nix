# M4 Mac mini
_: {
  imports = [
    ./storyteller-worker.nix
    ./book-worker-native.nix
    ./peekaboo-mcp.nix
  ];
  # Native qBittorrent and Mousehole are the active book worker.

  homebrew.casks = [
    # The local Work executor copies bundled plugins and rewrites their configuration.
    # The Nix bundle's read-only permissions make this fail and block Dot connections.
    "chatgpt"
    "grok-bot"
    "middleclick"
  ];

  # Homebrew core's peekaboo formula is an unsigned source build. The signed,
  # notarized CLI is published from this tap, and cleanup = "zap" would remove
  # both the tap and the formula unless they are listed here.
  homebrew.taps = [ "openclaw/tap" ];
  homebrew.brews = [ "openclaw/tap/peekaboo" ];

  # Open-source tailscaled (not the GUI app), since only it can act as a Tailscale SSH server.
  # After the first switch: sudo tailscale up --ssh --advertise-exit-node
  services.tailscale.enable = true;

  # Always-on server: never sleep, and come back on its own after a power cut or a hang.
  power = {
    sleep.computer = "never";
    restartAfterPowerFailure = true;
    restartAfterFreeze = true;
  };

  system.stateVersion = 6;
}
