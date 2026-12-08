{ inputs, pkgs, ... }:
{
  home.packages = with pkgs; [
    inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system}.claude-code
    inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system}.codex
    bitwarden-cli
    gh
    nixfmt
    nodejs
    ripgrep
    typst
    uv
  ];
}
