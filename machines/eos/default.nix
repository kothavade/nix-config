# M4 Mac mini
_: {
  imports = [
    ./storyteller-worker.nix
    ./book-worker-native.nix
  ];
  # Native qBittorrent and Mousehole are the active book worker.

  deployReport.services = [
    "estie"
    "eos-native-qbittorrent"
    "eos-native-mousehole"
    "tailscaled"
  ];

  homebrew.casks = [
    "middleclick"
    # Controls this Mac from an iPhone. The full name is what taps and trusts it.
    "saffsanity/sill/sill"
  ];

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
