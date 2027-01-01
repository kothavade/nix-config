# Temporary: only on the ci/native-email branch.
let
  flake = builtins.getFlake (toString ../.);
  pkgs = flake.inputs.nixpkgs.legacyPackages.x86_64-linux;
in
pkgs.testers.runNixOSTest {
  name = "email-mcp";
  nodes.eris =
    { ... }:
    {
      networking.nameservers = [ "1.1.1.1" ];
      users.users.ved = {
        isNormalUser = true;
        uid = 1000;
      };
      specialisation.native.configuration.imports = [ ../machines/eris/email-mcp.nix ];
    };
  testScript = builtins.readFile ./test.py;
}
