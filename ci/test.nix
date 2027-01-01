# Temporary: only on the ci/native-email branch.
let
  flake = builtins.getFlake (toString ../.);
  pkgs = flake.inputs.nixpkgs.legacyPackages.x86_64-linux;
in
pkgs.testers.runNixOSTest {
  name = "email-mcp";
  nodes.eris =
    { lib, pkgs, ... }:
    {
      imports = [ ../machines/eris/email-mcp.nix ];
      networking.nameservers = [
        "1.1.1.1"
        "169.254.169.254"
      ];
      systemd.services.email-mcp.startAt = lib.mkForce "*:*:0/15";
      systemd.timers.email-mcp.timerConfig.AccuracySec = "1s";
      virtualisation.memorySize = 2048;
      environment.systemPackages = [
        pkgs.jq
        pkgs.nodejs-slim_24
        pkgs.acl
      ];
      # What the container left.
      systemd.tmpfiles.rules = [
        "d /var/lib/email-mcp/state/scheduled 0755 1000 1000 -"
        "f /var/lib/email-mcp/state/scheduled/old.json 0644 1000 1000 - {}"
        "f /var/lib/email-mcp/data/audit.log 0644 1000 1000 - old"
      ];
    };
  testScript = builtins.readFile ./test.py;
}
