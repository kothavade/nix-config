{ inputs, ... }:
{
  # comin's NixOS module takes its package from pkgs, so the overlay has to provide it.
  # The Macs set services.comin.package themselves (modules/darwin/comin.nix).
  nixpkgs.overlays = [ inputs.comin.overlays.default ];
  # Lets normal users run `comin status`. Upstream leaves the socket root-only by default.
  services.comin.grpc.unix_socket_group = "users";

  time.timeZone = "America/New_York";

  i18n.defaultLocale = "en_US.UTF-8";

  services.tailscale.enable = true;

  security.sudo.extraConfig = ''
    Defaults env_reset,pwfeedback
  '';

  nix.gc = {
    automatic = true;
    dates = "weekly";
    options = "--delete-older-than 14d";
  };
}
