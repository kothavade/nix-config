# Claude Code, with a Remote Control server that lets claude.ai and the Claude app start sessions
# on this machine. It only makes outbound connections; nothing listens here.
#
# Sessions run as the login user, whose passwordless sudo makes them root-capable. The service is
# skipped until `claude-remote-setup` has been run once: signing in, enabling Remote Control and
# trusting the folder all need a person at a terminal. Claude logins also expire after a few weeks,
# using them does not extend them, and Remote Control takes no longer-lived token, so run the setup
# again before then. `claude auth status --text` shows the date.
{
  config,
  inputs,
  pkgs,
  user,
  ...
}:
let
  claude = inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system}.claude-code;
  inherit (config.users.users.${user}) home;
  # Claude Code never saves trust for the home folder itself, so the server gets its own.
  workDir = "${home}/claude";
  stateDir = "${home}/.local/state/claude-remote-control";
  marker = "${stateDir}/ready";
  unit = "claude-remote-control.service";

  server = pkgs.writeShellApplication {
    name = "claude-remote-control";
    text = ''
      # User services get a minimal PATH. Load the login environment so that sessions find sudo and
      # the installed tools.
      set +u
      # shellcheck source=/dev/null
      . /etc/set-environment
      set -u
      # Lets the nightly check below tell which version is running.
      echo ${claude} >"$XDG_RUNTIME_DIR/claude-remote-control.version"
      exec ${claude}/bin/claude remote-control --name eris --spawn same-dir
    '';
  };

  setup = pkgs.writeShellApplication {
    name = "claude-remote-setup";
    runtimeInputs = [
      claude
      pkgs.coreutils
      pkgs.systemd
    ];
    text = ''
      if [ "$(id -un)" != ${user} ]; then
        echo "Run this as ${user}, without sudo." >&2
        exit 1
      fi
      # Not every way in (Tailscale SSH, for one) sets this. Lingering keeps the directory there.
      export XDG_RUNTIME_DIR="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"

      mkdir -p ${workDir} ${stateDir}
      cd ${workDir}
      claude auth login

      if [ ! -e ${marker} ]; then
        echo
        echo "Claude will now ask to trust ${workDir} and to enable Remote Control."
        echo "Say yes to both. Once it says Connected, press Ctrl+C to hand over to the service."
        echo
        # Ctrl+C should end claude, not this script.
        trap : INT
        ${server}/bin/claude-remote-control || true
        trap - INT
        touch ${marker}
      fi

      echo "Starting the service..."
      systemctl --user daemon-reload
      systemctl --user restart ${unit}
      # Without trust or a sign-in, the server exits within a few seconds.
      sleep 15
      if ! systemctl --user is-active --quiet ${unit}; then
        journalctl --user -u ${unit} -n 20 --no-pager || true
        systemctl --user stop ${unit}
        rm -f ${marker}
        echo "Remote Control did not stay up, so the service is off. Run this again to retry." >&2
        exit 1
      fi
      echo "Done. eris is now available at https://claude.ai/code and in the Claude app."
    '';
  };
in
{
  users.users.${user} = {
    packages = [
      claude
      setup
    ];
    # Start the user's services at boot, without a login.
    linger = true;
  };

  systemd.user.services.claude-remote-control = {
    description = "Claude Code Remote Control";
    unitConfig = {
      ConditionUser = user;
      ConditionPathExists = marker;
      # The server exits after about 10 minutes offline, so keep retrying for as long as it takes.
      StartLimitIntervalSec = 0;
    };
    wantedBy = [ "default.target" ];
    # A deploy should not kill the session that pushed it. The nightly check applies updates.
    restartIfChanged = false;
    serviceConfig = {
      ExecStart = "${server}/bin/claude-remote-control";
      WorkingDirectory = workDir;
      Restart = "always";
      # Back off from 10 seconds to 5 minutes, which is also the pace while signed out.
      RestartSec = "10s";
      RestartSteps = 5;
      RestartMaxDelaySec = "5min";
      # One session running out of memory should not take down the others.
      OOMPolicy = "continue";
    };
  };

  # Move the server to the deployed version overnight. The restart interrupts any session still at
  # work, so it only happens when the version has changed. This is a system unit because a deploy
  # does not start new timers in a user manager that is already running.
  systemd.services.claude-remote-control-update = {
    description = "Restart Claude Code Remote Control if its version changed";
    serviceConfig = {
      Type = "oneshot";
      User = user;
    };
    script = ''
      export XDG_RUNTIME_DIR="/run/user/$(id -u)"
      running="$(cat "$XDG_RUNTIME_DIR/claude-remote-control.version" 2>/dev/null || true)"
      if [ "$running" != ${claude} ]; then
        systemctl --user daemon-reload
        # Leaves the server alone if it is not running.
        systemctl --user try-restart ${unit}
      fi
    '';
  };
  systemd.timers.claude-remote-control-update = {
    wantedBy = [ "timers.target" ];
    # After reboot-if-needed, which already restarts everything on the nights it reboots.
    timerConfig.OnCalendar = "*-*-* 04:30:00";
  };
}
