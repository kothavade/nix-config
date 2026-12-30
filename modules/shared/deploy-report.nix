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
        service_state() { systemctl show --property=ActiveState --value "$1"; }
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
    ++ lib.optional (!isDarwin) config.systemd.package;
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
        # Only on this testing branch: what Pared printed, and what is left of the models.
        {
          echo "== boot"
          /usr/sbin/sysctl -n kern.boottime || true
          /bin/date
          /bin/ps axo pid,lstart,command | grep -iE 'qbittorrent|mousehole|estie|tailscaled|comin ' | grep -v grep | cut -c1-170 || true
          for l in eos-native-qbittorrent eos-native-mousehole estie; do
            echo "-- $l"
            /bin/launchctl print "system/org.nixos.$l" | grep -E '^.(state|runs|last exit code) =' || true
          done
          echo "== cleanup"
          grep -A 14 'Removing disabled Apple' /var/log/comin.log | tail -n 15 | cut -c1-400 || true
          echo "== folders (links = entries + 2)"
          for d in GenerativeModels Visual CodeLM; do
            for q in "" /purpose_auto; do
              /usr/bin/stat -f '%l links, changed %Sc, %N' "/System/Library/AssetsV2/com_apple_MobileAsset_UAF_FM_$d$q" || true
            done
          done
          /bin/ls -la /System/Library/AssetsV2/locks/com.apple.UnifiedAssetFramework/com.apple.modelcatalog || true
          /bin/ls -la /Users/ved/.local/state/pared || true
          echo "== mobileassetd since boot"
          timeout 80 /usr/bin/log show --last 30m --style compact --predicate "process == 'mobileassetd' AND eventMessage CONTAINS 'GenerativeModels' AND (eventMessage CONTAINS 'purged' OR eventMessage CONTAINS 'liminate' OR eventMessage CONTAINS 'unable to remove')" | cut -c1-420 | tail -n 40 || true
          for args in "models status foundationModels" "profile status"; do
            echo "== pared $args"
            # shellcheck disable=SC2086
            timeout 60 /bin/launchctl asuser 501 /usr/bin/sudo -u ved --set-home /etc/profiles/per-user/ved/bin/pared $args 2>&1 | head -c 4000 || true
          done
          echo "== disk"
          /bin/df -h /System/Volumes/Data || true
          echo "== lookups that failed, by hour"
          grep 'no such host' /var/log/comin.log | grep -oE '20[0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]' | uniq -c | tail -n 30 || true
        } >log.txt 2>&1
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
    description = "Services whose state goes into the report: systemd units, or launchd daemons by their name in this config.";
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
