# M4 Mac mini
_: {
  imports = [
    ./storyteller-worker.nix
    ./book-worker.nix
    ./book-worker-native.nix
  ];
  # Arming only installs the native jobs. The explicit local crossover markers
  # govern which client can start and keep the Docker rollback launcher available.
  local.eosNativeBookWorker.enable = true;


  homebrew.casks = [
    # The local Work executor copies bundled plugins and rewrites their configuration.
    # The Nix bundle's read-only permissions make this fail and block Dot connections.
    "chatgpt"
    "middleclick"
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
