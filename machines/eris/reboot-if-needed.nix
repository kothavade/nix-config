# comin switches in place, but a new kernel or initrd only applies on boot. Restart overnight when
# the system GRUB starts next has a different one from what booted (the same comparison as
# system.autoUpgrade.allowReboot).
#
# It reads GRUB's own default entry because that is what a restart really gets. comin keeps its
# generations in /nix/var/nix/profiles/system-profiles/comin and never moves
# /nix/var/nix/profiles/system, which only follows `make eris`. Deploying `testing-eris` leaves the
# default entry alone, so that never causes a restart.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.comin;
  state = "/var/lib/reboot-if-needed";

  check = pkgs.writeShellApplication {
    name = "reboot-if-needed";
    runtimeInputs = [
      cfg.package
      config.systemd.package
      pkgs.coreutils
      pkgs.diffutils
      pkgs.gawk
      pkgs.jq
    ];
    text = ''
      comin_idle() {
        timeout 20 comin status --json --unix-socket-path ${cfg.grpc.unix_socket_path} \
          | jq -e '[.builder.is_evaluating, .builder.is_building, .deployer.is_deploying] | any | not' >/dev/null
      }
      # Give a running deploy until 4:20, well before Claude Code's own update at 4:30.
      deadline=$((SECONDS + 1200))
      until comin_idle; do
        if [ "$SECONDS" -ge "$deadline" ]; then
          echo "comin is still deploying, or not answering; trying again tomorrow"
          exit 0
        fi
        sleep 15
      done

      # The first entry is the default: `linux ($drive1)//kernels/... init=/nix/store/.../init ...`,
      # then `initrd ($drive1)//kernels/...`, where the drive is /boot, which has its own partition.
      read -r kernel init < <(awk '$1 == "linux" { print $2, $3; exit }' /boot/grub/grub.cfg)
      read -r initrd < <(awk '$1 == "initrd" { print $2; exit }' /boot/grub/grub.cfg)
      next="''${init#init=}"
      next="''${next%/init}"

      booted="$(readlink /run/booted-system/{initrd,kernel,kernel-modules})"
      wanted="$(readlink "$next"/{initrd,kernel,kernel-modules})"
      if [ "$booted" = "$wanted" ]; then
        rm -f ${state}/attempted
        echo "Already running the kernel and initrd of $next"
        exit 0
      fi

      # From here on, a failure shows up under failed_units in the deploy report.
      if [ "$wanted" = "$(cat ${state}/attempted 2>/dev/null)" ]; then
        echo "The last restart was meant to start $next but did not; not trying again" >&2
        exit 1
      fi
      if ! cmp "/boot''${kernel#*)}" "$next/kernel" || ! cmp "/boot''${initrd#*)}" "$next/initrd"; then
        echo "/boot does not have the kernel and initrd of $next; not restarting" >&2
        exit 1
      fi

      echo "$wanted" >${state}/attempted
      echo "Restarting into $next"
      systemctl reboot
    '';
  };
in
{
  systemd.services.reboot-if-needed = {
    description = "Restart if the next boot has a new kernel or initrd";
    # A deploy in the middle of the wait must not stop or restart this.
    restartIfChanged = false;
    serviceConfig = {
      Type = "oneshot";
      StateDirectory = "reboot-if-needed";
      ExecStart = lib.getExe check;
    };
  };
  systemd.timers.reboot-if-needed = {
    wantedBy = [ "timers.target" ];
    timerConfig.OnCalendar = "*-*-* 04:00:00";
  };
}
