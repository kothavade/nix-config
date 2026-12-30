{ inputs, ... }:
{
  imports = [
    ./packages.nix
    ./git.nix
    ./ghostty.nix
    inputs.pared.homeManagerModules.default
  ];

  # No Siri or Apple Intelligence: turns them off and deletes the models. It needs macOS 27. Here
  # rather than in nix-darwin, because the deletion goes through a per-user macOS service. Approve the
  # profile by hand, once per Mac: `pared profile open --policy ~/.config/pared/policy.json`.
  programs.pared.enable = true;

  programs.fish.shellInit = ''
    set -gx SSH_AUTH_SOCK $HOME/.bitwarden-ssh-agent.sock
    fish_add_path --path /opt/homebrew/bin $HOME/.local/bin
  '';
}
