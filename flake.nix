{
  outputs =
    { nixpkgs, ... }@inputs:
    let
      user = "ved";
      mkSystem = import ./lib/mkSystem.nix { inherit nixpkgs inputs; };
      forAllSystems =
        f:
        nixpkgs.lib.genAttrs [ "aarch64-darwin" "aarch64-linux" ] (
          system: f nixpkgs.legacyPackages.${system}
        );
    in
    {
      darwinConfigurations.apollo = mkSystem "apollo" {
        inherit user;
        system = "aarch64-darwin";
        isDarwin = true;
        machine = ./machines/apollo.nix;
        homeStateVersion = "24.05";
      };
      darwinConfigurations.eos = mkSystem "eos" {
        inherit user;
        system = "aarch64-darwin";
        isDarwin = true;
        machine = ./machines/eos;
        homeStateVersion = "26.05";
      };
      nixosConfigurations.eris = mkSystem "eris" {
        inherit user;
        system = "aarch64-linux";
        machine = ./machines/eris;
        homeStateVersion = "26.05";
      };

      formatter = forAllSystems (pkgs: pkgs.nixfmt-tree);
      checks = nixpkgs.lib.genAttrs [ "aarch64-darwin" "aarch64-linux" "x86_64-linux" ] (system: {
        comin-activation = import ./lib/comin-package.nix {
          inherit inputs;
          pkgs = nixpkgs.legacyPackages.${system};
        };
      });
      # The commit hook uses this shell if nixfmt is unavailable on PATH.
      devShells = forAllSystems (pkgs: {
        default = pkgs.mkShellNoCC {
          packages = [ pkgs.nixfmt ];
          shellHook = "git config core.hooksPath .githooks";
        };
      });
    };

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";
    darwin.url = "github:nix-darwin/nix-darwin/master";
    darwin.inputs.nixpkgs.follows = "nixpkgs";
    home-manager.url = "github:nix-community/home-manager";
    home-manager.inputs.nixpkgs.follows = "nixpkgs";
    comin.url = "github:nlewo/comin";
    comin.inputs.nixpkgs.follows = "nixpkgs";
    # Keep Rex on this reviewed stable release. The vendor flake pins its own build inputs.
    rex.url = "https://pkgs.superlogical.com/rex/nix/stable/1.0.1.tar.gz";
    # Turns off Apple Intelligence and deletes its models. Pinned to a reviewed release, since it uses
    # private macOS interfaces.
    pared.url = "github:4evy/pared/6e620924b4110112b64e270aeaf2a6426b780574"; # 2.4.0
    pared.inputs.nixpkgs.follows = "nixpkgs";
    agenix.url = "github:ryantm/agenix";
    agenix.inputs.nixpkgs.follows = "nixpkgs";
    # Not following nixpkgs: its binary cache only hits for its own pinned nixpkgs.
    llm-agents.url = "github:numtide/llm-agents.nix";
    # Native Storyteller/estie packages. Keep the fork's own nixpkgs pin. Not `gitlab:`, whose
    # archives include the git LFS files, which Nix needed minutes and over 5 GB of memory to unpack.
    # There are no submodules: the flag gives this input its own key in Nix's fetcher cache. Without
    # it, a machine that ever fetched the same commit through `gitlab:` fails with a NAR hash mismatch.
    storyteller.url = "git+https://gitlab.com/kothavade/storyteller.git?ref=nix-native&shallow=1&submodules=1";
    no-clown-fiesta-ghostty.url = "github:no-clown-fiesta/no-clown-fiesta.ghostty";
    no-clown-fiesta-ghostty.flake = false;
  };
}
