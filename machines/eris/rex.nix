{
  inputs,
  pkgs,
  user,
  ...
}:
let
  rex = inputs.rex.packages.${pkgs.stdenv.hostPlatform.system}.default;
in
{
  # Keep the personal server and its state under the existing account.
  # Remote clients use the existing Tailscale SSH path, never a Rex TCP listener.
  users.users.${user} = {
    packages = [ rex ];
    linger = true;
  };

  systemd.user.sockets.rex = {
    description = "Rex Personal Server Socket";
    unitConfig.ConditionUser = user;
    wantedBy = [ "sockets.target" ];
    socketConfig = {
      ListenStream = "%t/rex/server.sock";
      SocketMode = "0600";
      DirectoryMode = "0700";
      RemoveOnStop = true;
    };
  };

  systemd.user.services.rex = {
    description = "Rex Personal Server";
    unitConfig.ConditionUser = user;
    # With lingering, the user manager starts this target at boot.
    wantedBy = [ "default.target" ];
    # Switching generations should not kill programs in open Rex terminals.
    restartIfChanged = false;
    serviceConfig = {
      Type = "notify";
      NotifyAccess = "main";
      # When started eagerly, systemd still owns and hands over the private socket.
      Sockets = "rex.socket";
      ExecStart = "${rex}/bin/rex server run --log-format text";
      Environment = [
        "GODEBUG="
        "REX_CGROUP_DELEGATED=1"
      ];
      Restart = "on-failure";
      RestartSec = "5s";
      KillMode = "mixed";
      OOMPolicy = "continue";
      OOMScoreAdjust = 0;
      Delegate = true;
      DelegateSubgroup = "server";
    };
  };
}
