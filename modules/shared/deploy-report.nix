# Reports what this machine is running after a deploy, so a rebuild can be confirmed from anywhere.
#
# comin deploys on its own, and CI only evaluates, so nothing off the machine would otherwise show
# that a commit built and switched. Every two minutes this reads comin's state and, if the outcome
# changed, commits it to this machine's branch of the private repo kothavade/deploy-reports. It
# polls rather than using comin's post-deployment hook, which never runs when a build fails or a
# commit is skipped.
#
# It pushes with the machine's SSH host key, registered as a deploy key with write access on that
# repo only. See "Checking a deploy" in the README.
{
  config,
  lib,
  options,
  pkgs,
  ...
}:
let
  cfg = config.deployReport;
  isDarwin = options ? launchd;
  state = "/var/lib/deploy-report";
  host = config.networking.hostName;

  serviceStates =
    if isDarwin then
      ''
        service_state() {
          local info
          info="$(/bin/launchctl print "system/$1" 2>/dev/null)" || { echo "not loaded"; return; }
          # "running", or e.g. "not running, last exit code 78".
          awk -F' = ' '
            $1 == "\tstate" { state = $2 }
            $1 == "\tlast exit code" { code = $2 }
            END { print state (state == "running" ? "" : ", last exit code " code) }
          ' <<<"$info"
        }
        failed_units() { :; }
        comin_log() { tail -n 50 /var/log/comin.log 2>/dev/null || true; }
      ''
    else
      ''
        service_state() {
          case "$1" in
            # Asks the user's own systemd, as that user, without opening a login session.
            */*)
              local user="''${1%%/*}" uid
              uid="$(id -u "$user")"
              setpriv --reuid="$uid" --regid="$(id -g "$user")" --clear-groups \
                env XDG_RUNTIME_DIR="/run/user/$uid" \
                systemctl --user show --property=ActiveState --value "''${1#*/}" || echo unknown
              ;;
            *) systemctl show --property=ActiveState --value "$1" ;;
          esac
        }
        failed_units() { systemctl list-units --state=failed --plain --no-legend | awk '{ print $1 }'; }
        comin_log() { journalctl --unit=comin --lines=50 --no-pager --output=cat || true; }
      '';
  serviceId = name: if isDarwin then config.launchd.daemons.${name}.serviceConfig.Label else name;

  report = pkgs.writeShellApplication {
    name = "deploy-report";
    runtimeInputs = [
      config.services.comin.package
      pkgs.coreutils
      pkgs.gawk
      pkgs.git
      pkgs.jq
      pkgs.openssh
    ]
    ++ lib.optionals (!isDarwin) [
      config.systemd.package
      pkgs.util-linux
    ];
    text = ''
      umask 077
      mkdir -p ${state}/repo
      export HOME=${state}
      export GIT_SSH_COMMAND="ssh -F /dev/null -i /etc/ssh/ssh_host_ed25519_key -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=20"
      cd ${state}/repo
      ${serviceStates}

      comin="$(timeout 20 comin status --json --unix-socket-path ${config.services.comin.grpc.unix_socket_path})" || comin=null
      services="$(
        while read -r name id; do
          [ -z "$name" ] || printf '%s\t%s\n' "$name" "$(service_state "$id")"
        done <<'EOF' | jq -cRn '[inputs | split("\t") | { (.[0]): .[1] }] | add // {}'
      ${lib.concatMapStringsSep "\n" (name: "${name} ${serviceId name}") cfg.services}
      EOF
      )"
      report="$(jq -f ${./deploy-report.jq} \
        --arg host ${lib.escapeShellArg host} \
        --arg system "$(readlink -f /run/current-system)" \
        --argjson services "$services" \
        --arg failed_units "$(failed_units)" \
        <<<"$comin")"
      result="$(jq -r .result <<<"$report")"
      case "$result" in
        evaluating | building | switching) exit 0 ;;
      esac

      if [ ! -d .git ]; then
        remote=git@github.com:kothavade/deploy-reports.git
        # Stop here while GitHub can't be reached, rather than start a second history.
        git ls-remote -q "$remote" >/dev/null
        git init -q -b ${host}
        git remote add origin "$remote"
        # Carry on from an earlier history, if there is one.
        if git fetch -q origin ${host}; then
          git reset -q --hard FETCH_HEAD
        fi
      fi
      if [ "$report" != "$(cat report.json 2>/dev/null)" ]; then
        echo "$report" >report.json
        # Only taken when the outcome changes, because comin's log never stops growing.
        : >log.txt
        case "$result" in
          *failed) comin_log >log.txt ;;
        esac
        git add report.json log.txt
        git -c user.name=${host} -c user.email=deploy-report@${host} commit -q --allow-empty \
          -m "$(jq -r '"\(.result): \(.attempted_commit // .running_commit // "unknown" | .[:7])"' <<<"$report")"
      fi
      # Also retries a push that failed last time.
      if [ "$(git rev-parse HEAD)" != "$(git rev-parse -q --verify origin/${host})" ]; then
        git push -q origin HEAD:${host}
      fi
    '';
  };
in
{
  options.deployReport.enable = lib.mkOption {
    type = lib.types.bool;
    default = true;
    description = "Whether to push reports. Needs the machine's host key as a deploy key on deploy-reports.";
  };
  options.deployReport.services = lib.mkOption {
    type = lib.types.listOf lib.types.str;
    default = [ ];
    description = "Services whose state goes into the report: systemd units (a user's own as `user/unit`), or launchd daemons by their name in this config.";
  };

  config = lib.mkIf cfg.enable (
    if isDarwin then
      {
        launchd.daemons.deploy-report = {
          command = lib.getExe report;
          serviceConfig = {
            RunAtLoad = true;
            StartInterval = 120;
            StandardOutPath = "/var/log/deploy-report.log";
            StandardErrorPath = "/var/log/deploy-report.log";
          };
        };
      }
    else
      {
        systemd.services.deploy-report = {
          description = "Report this machine's deployed commit";
          wants = [ "network-online.target" ];
          after = [ "network-online.target" ];
          serviceConfig = {
            Type = "oneshot";
            ExecStart = lib.getExe report;
          };
        };
        systemd.timers.deploy-report = {
          wantedBy = [ "timers.target" ];
          timerConfig.OnCalendar = "*:0/2";
        };
      }
  );
}
