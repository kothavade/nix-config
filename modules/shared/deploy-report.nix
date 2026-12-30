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
          echo "== cleanup"
          grep -A 14 'Removing disabled Apple' /var/log/comin.log | tail -n 15 | cut -c40-300 || true
          /usr/bin/stat -f '%l links, changed %Sc, %N' /System/Library/AssetsV2/com_apple_MobileAsset_UAF_FM_GenerativeModels/purpose_auto || true
          # Pieces removed since the restart, as id and bytes, and when each was downloaded.
          timeout 100 /usr/bin/log show --start '2026-12-30 10:28:40' --style compact --predicate "process == 'mobileassetd' AND eventMessage CONTAINS '_removeDescriptorFromFilesystem} ' AND eventMessage CONTAINS 'dropDescriptor'" >/tmp/pared-dropped.txt || true
          echo "== removed since the restart"
          gawk 'match($0, /assetType:([^|]*)/, t) { r = /unable to/ ? "FAILED" : "removed"; k = $1 " " substr($2, 1, 5) " " r " " t[1]; n[k]++; if (match($0, /network:([0-9]+)/, m)) b[k] += m[1] } END { for (k in n) printf "%s: %d pieces, %.2f GB\n", k, n[k], b[k] / 1e9 }' /tmp/pared-dropped.txt | sort || true
          rm -f /tmp/pared-dropped.txt
          echo "== downloads by minute"
          timeout 200 /usr/bin/log show --start '2026-12-30 02:42:00' --style compact --predicate "process == 'mobileassetd' AND eventMessage CONTAINS 'UAF.FM.GenerativeModels' AND (eventMessage CONTAINS 'DownloadSucceeded' OR eventMessage CONTAINS 'startDownload' OR eventMessage CONTAINS 'START_DOWNLOAD' OR eventMessage CONTAINS 'NEED_LOCK' OR eventMessage CONTAINS 'DOWNLOAD_SET' OR eventMessage CONTAINS 'NEED_SET')" >/tmp/pared-dl.txt || true
          wc -l /tmp/pared-dl.txt || true
          cut -c1-16 /tmp/pared-dl.txt | sort | uniq -c | tail -n 40 || true
          grep -oE 'requestMessage:[^|]*\|specifier[^|]*' /tmp/pared-dl.txt | cut -c1-260 | sort | uniq -c | sort -rn | head -n 8 || true
          head -n 4 /tmp/pared-dl.txt | cut -c1-900 || true
          rm -f /tmp/pared-dl.txt
          echo "== who asks for the models"
          timeout 100 /usr/bin/log show --start '2026-12-30 10:19:00' --style compact --predicate "process == 'assetsubscriptiond' AND (eventMessage CONTAINS[c] 'subscri') AND eventMessage CONTAINS 'modelcatalog'" | cut -c1-500 | head -n 25 || true
          echo "== disk"
          /bin/df -h /System/Volumes/Data || true
          grep 'no such host' /var/log/comin.log | tail -n 2 | cut -c1-500 || true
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
