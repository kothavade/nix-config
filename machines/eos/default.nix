# M4 Mac mini
{ inputs, user, ... }:
{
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

  homebrew.casks = [ "middleclick" ];

  # Open-source tailscaled (not the GUI app), since only it can act as a Tailscale SSH server.
  # After the first switch: sudo tailscale up --ssh --advertise-exit-node
  services.tailscale.enable = true;

  # No Siri or Apple Intelligence. In Home Manager rather than nix-darwin, because deleting the models
  # goes through a per-user macOS service. It leaves a profile to approve by hand in
  # ~/.config/pared/disable-apple-intelligence.mobileconfig.
  home-manager.users.${user} = {
    imports = [ inputs.pared.homeManagerModules.default ];
    programs.pared.enable = true;
  };

  # Always-on server: never sleep, and come back on its own after a power cut or a hang.
  power = {
    sleep.computer = "never";
    restartAfterPowerFailure = true;
    restartAfterFreeze = true;
  };

  system.stateVersion = 6;
}
