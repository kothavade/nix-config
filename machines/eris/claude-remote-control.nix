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
  lib,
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

  # Where Claude Code saves that Remote Control is enabled and the folder is trusted.
  allowed = pkgs.writeShellApplication {
    name = "claude-remote-allowed";
    runtimeInputs = [ pkgs.jq ];
    text = ''
      jq -e '.remoteDialogSeen and .projects["${workDir}"].hasTrustDialogAccepted' \
        ${home}/.claude.json >/dev/null 2>&1
    '';
  };

  # The setup was finished, or stopped after everything it needed was saved.
  ready = pkgs.writeShellApplication {
    name = "claude-remote-ready";
    runtimeInputs = [ allowed ];
    text = "[ -e ${marker} ] || { [ ! -e ${stateDir}/failed ] && claude-remote-allowed; }";
  };

  setup = pkgs.writeShellApplication {
    name = "claude-remote-setup";
    runtimeInputs = [
      claude
      pkgs.coreutils
      pkgs.systemd
      ready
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

      # After a start that failed, leave the server up for whatever else it asks.
      if ! claude-remote-ready; then
        echo
        echo "Claude will now ask to trust ${workDir} and to enable Remote Control."
        echo "Say yes to both. The service then takes over by itself. If Claude says Connected and"
        echo "stays there, press Ctrl+C."
        echo
        # Ends the server below once both are saved. Should a later version save them elsewhere,
        # Ctrl+C still hands over. The service can start from then on, even if
        # this terminal goes away first.
        pidfile="$XDG_RUNTIME_DIR/claude-remote-setup.pid"
        (
          until claude-remote-ready; do sleep 1; done
          touch ${marker}
          # Let it finish connecting, so that it also disconnects properly.
          sleep 5
          kill -INT "$(cat "$pidfile")"
          sleep 15
          kill -KILL "$(cat "$pidfile")"
        ) 2>/dev/null &
        watcher=$!
        # Ctrl+C should end claude, not this script.
        trap : INT
        # shellcheck disable=SC2016
        bash -c 'echo $$ >"$0"; exec ${server}/bin/claude-remote-control' "$pidfile" || true
        trap - INT
        kill "$watcher" 2>/dev/null || true
        # A killed server can leave the terminal without echo.
        stty sane 2>/dev/null || true
      fi
      touch ${marker}

      echo
      echo "Starting the service..."
      systemctl --user daemon-reload
      systemctl --user restart ${unit}
      # Without trust or a sign-in, the server exits within a few seconds, and systemd tries again.
      sleep 15
      if ! systemctl --user is-active --quiet ${unit} \
        || [ "$(systemctl --user show --property=NRestarts --value ${unit})" != 0 ]; then
        journalctl --user -u ${unit} -n 20 --no-pager || true
        systemctl --user stop ${unit}
        rm -f ${marker}
        touch ${stateDir}/failed
        echo
        echo "NOT RUNNING: Remote Control did not stay up, so the service is off. The lines above say why. Run this again to retry." >&2
        exit 1
      fi
      rm -f ${stateDir}/failed
      echo "RUNNING: eris is available at https://claude.ai/code and in the Claude app, and comes back by"
      echo "itself after a restart. You can close this terminal."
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
      # The server exits after about 10 minutes offline, so keep retrying for as long as it takes.
      StartLimitIntervalSec = 0;
    };
    wantedBy = [ "default.target" ];
    # A deploy should not kill the session that pushed it. The nightly check applies updates.
    restartIfChanged = false;
    serviceConfig = {
      # Skips the service, rather than failing it, until the setup has been run.
      ExecCondition = lib.getExe ready;
      ExecStart = "${server}/bin/claude-remote-control";
      # The dash allows for the folder not being there before the setup.
      WorkingDirectory = "-${workDir}";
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
      # Take over from a setup that was never finished, once its terminal is gone.
      if [ ! -e ${marker} ] && ${lib.getExe ready} \
        && ! readlink /proc/[0-9]*/exe 2>/dev/null | grep -q -e -claude-code-; then
        mkdir -p ${stateDir}
        touch ${marker}
        systemctl --user start ${unit}
      fi
    '';
  };
  systemd.timers.claude-remote-control-update = {
    wantedBy = [ "timers.target" ];
    # After reboot-if-needed, which already restarts everything on the nights it reboots.
    timerConfig.OnCalendar = "*-*-* 04:30:00";
  };
}
