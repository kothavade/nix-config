# Oracle Cloud A1 (aarch64) server, originally installed with nixos-infect.
{ pkgs, user, ... }:
{
  imports = [
    ./claude-remote-control.nix
    ./email-mcp.nix
    ./hardware-configuration.nix
    ./reboot-if-needed.nix
    ./rex.nix
    ./storyteller.nix
  ];

  deployReport.services = [
    "storyteller.service"
    "storyteller-serve.service"
    "cloudflared-storyteller.service"
    "email-mcp.service"
    "tailscaled.service"
    "${user}/claude-remote-control.service"
  ];

  boot.tmp.cleanOnBoot = true;
  zramSwap.enable = true;

  # Workaround for https://github.com/NixOS/nix/issues/8502
  services.logrotate.checkConfig = false;

  networking = {
    domain = "";
    interfaces.enp0s6.useDHCP = true;
    # Cloudflare's resolver first: it picks up new kothavade.com records at once, where Oracle's
    # (169.254.169.254, which also answers *.oraclevcn.com names) kept a cached miss for 30 minutes.
    nameservers = [
      "1.1.1.1"
      "169.254.169.254"
    ];
    firewall = {
      enable = true;
      trustedInterfaces = [ "tailscale0" ];
    };
  };

  # Only reachable over Tailscale.
  services.openssh = {
    enable = true;
    openFirewall = false;
    settings = {
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
      PermitRootLogin = "no";
    };
  };
  services.tailscale = {
    useRoutingFeatures = "server";
    openFirewall = true;
    extraSetFlags = [
      "--ssh"
      "--advertise-exit-node"
    ];
  };

  users.users.${user} = {
    isNormalUser = true;
    extraGroups = [ "wheel" ];
    shell = pkgs.fish;
    initialHashedPassword = "!";
    openssh.authorizedKeys.keys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIN9SDEnJI+ueh1lXbrTpG2hoHtc6RfjRxd0RTXjjDdkB ved@kothavade.com"
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJOAm1RLAlDnqjZeSuABKIpRERsIsWxJvtWh8YIPE8iU bw"
    ];
  };
  security.sudo.wheelNeedsPassword = false;

  environment.systemPackages = with pkgs; [
    git
    curl
    vim
    htop
    tmux
    ghostty.terminfo
  ];

  system.stateVersion = "23.11";
}
