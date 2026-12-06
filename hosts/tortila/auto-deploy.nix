# Auto-deploy: tortila follows signed GitHub master by itself, with
# nixpkgs-stable at its channel's current head.
#
#   every 5 min   master moved → build that commit and switch.
#   04:30         anything moved (master or the channel) → build and switch;
#                 then, if the running kernel, initrd or kernel modules
#                 aren't the booted ones any more, reboot. Postponed to the
#                 next night while a btrfs scrub runs.
#
# Master is fetched through upd's URL (modules/upd.nix), so an unsigned tip
# is refused here as well.
#
# nixpkgs-stable runs ahead of the flake.lock in git: the channel head goes
# in with --override-input (the inputs that follow it follow along), so
# security fixes land within a day without a commit. Trust is the same as
# for `nix flake update` in updf: the branch named in the signed flake.nix
# (nixos-26.11 today; a release bump there carries over by itself). The
# other inputs, nixpkgs-unstable included, stay as locked in master and move
# with updf.
#
# Reboots are safe for the disk: a new kernel is signed with the same key,
# so PCR 7 and the TPM unlock don't change (default.nix). A kernel that
# doesn't come up is handled by boot counting (default.nix): after three
# failed tries systemd-boot boots the previous generation, and
# boot-generation-check below alerts.
#
# Success is quiet; a failure alerts through alert@ (monitoring.nix). A
# master commit that fails is not retried every 5 minutes, only at night.
#
# Deploy right away: `upd` (starts auto-deploy@now and shows its log; never
# reboots). Logs: journalctl -u 'auto-deploy@*'
{
  config,
  lib,
  pkgs,
  ...
}:

let
  host = config.networking.hostName;

  deploy = pkgs.writeShellApplication {
    name = "auto-deploy";
    runtimeInputs = with pkgs; [
      coreutils
      gitMinimal
      jq
      util-linux # flock
      config.nix.package
      config.systemd.package
    ];
    text = ''
      mode=$1 # push | nightly | now
      state=/var/lib/auto-deploy
      exec 9>"$state/lock"
      flock 9

      # The kernel, initrd and modules of the running generation differ from
      # the booted ones: only a reboot applies them.
      reboot_if_needed() {
        local booted current
        booted=$(readlink -f /run/booted-system/{initrd,kernel,kernel-modules})
        current=$(readlink -f /run/current-system/{initrd,kernel,kernel-modules})
        [ "$booted" = "$current" ] && return 0
        if [ -n "$(systemctl list-units --state=active --no-legend 'btrfs-scrub@*')" ]; then
          echo "New kernel waits for a reboot, but a scrub is running; next night."
          return 0
        fi
        echo "Rebooting into the new kernel."
        systemctl reboot
      }

      deploy() {
        local master src origin owner repo ref chan new
        # GitHub unreachable: quiet, the next run tries again.
        if ! master=$(git ls-remote --exit-code ${config.upd.repo} refs/heads/master | cut -f1); then
          echo "GitHub unreachable."
          return 0
        fi
        if [ "$mode" = push ] && [ "$master" = "$(cat "$state/tried" 2>/dev/null)" ]; then
          return 0
        fi
        echo "$master" >"$state/tried"

        src="${config.upd.flake}&rev=$master"
        # Fetches master and checks the signature on it.
        origin=$(nix flake metadata --json "$src" |
          jq -er '.locks.nodes."nixpkgs-stable".original
            | select(.type == "github") | "\(.owner) \(.repo) \(.ref)"')
        read -r owner repo ref <<<"$origin"
        chan=$(git ls-remote --exit-code "https://github.com/$owner/$repo" "refs/heads/$ref" | cut -f1)

        if [ "$mode" != push ] && [ "$master $chan" = "$(cat "$state/deployed" 2>/dev/null)" ] &&
          [ "$(readlink -f /run/current-system)" = "$(readlink -f "$state/result")" ]; then
          echo "Up to date: master $master, $ref $chan."
          return 0
        fi

        echo "Building master $master with $ref $chan."
        nix build --out-link "$state/result" \
          "$src#nixosConfigurations.${host}.config.system.build.toplevel" \
          --override-input nixpkgs-stable "github:$owner/$repo/$chan"
        new=$(readlink -f "$state/result")
        if [ "$new" != "$(readlink -f /run/current-system)" ]; then
          # Activates in its own unit, so this service being restarted or
          # stopped by the switch can't cut it short.
          ${config.system.build.nixos-rebuild}/bin/nixos-rebuild --no-reexec switch --store-path "$new"
        fi
        echo "$master $chan" >"$state/deployed"
        if [ "$(readlink -f /run/current-system/kernel)" != "$(readlink -f /run/booted-system/kernel)" ]; then
          echo "New kernel: reboot at 04:30 (or now: doas systemctl reboot)."
        fi
      }

      # On EXIT, so it also runs when the deploy fails (a kernel from an
      # earlier deploy may be waiting). The trap keeps the exit status.
      # Not `deploy || …`: that would switch off set -e inside deploy.
      if [ "$mode" = nightly ]; then
        trap reboot_if_needed EXIT
      fi
      deploy
    '';
  };
in
{
  upd.autoDeploy = true;

  systemd.services."auto-deploy@" = {
    description = "Deploy signed master (%i)";
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    # The switch must not stop or restart the unit that runs it.
    restartIfChanged = false;
    unitConfig.X-StopOnRemoval = false;
    environment.HOME = "/root";
    serviceConfig = {
      Type = "oneshot";
      StateDirectory = "auto-deploy";
      ExecStart = "${lib.getExe deploy} %i";
    };
  };

  systemd.timers."auto-deploy@push" = {
    wantedBy = [ "timers.target" ];
    timerConfig.OnCalendar = "*:0/5";
  };
  systemd.timers."auto-deploy@nightly" = {
    wantedBy = [ "timers.target" ];
    timerConfig.OnCalendar = "*-*-* 04:30";
  };

  # Alerts when this boot isn't the newest generation: systemd-boot gave up
  # on it after three failed boots (boot counting) and fell back. Only at
  # boot: after a switch, current and booted differ anyway.
  systemd.services.boot-generation-check = {
    description = "Booted the newest generation";
    wantedBy = [ "multi-user.target" ];
    restartIfChanged = false;
    serviceConfig.Type = "oneshot";
    script = ''
      booted=$(readlink -f /run/booted-system)
      [ "$booted" = "$(readlink -f /run/current-system)" ] || exit 0
      newest=$(readlink -f /nix/var/nix/profiles/system)
      if [ "$booted" != "$newest" ]; then
        echo "Booted $booted, but the newest generation is $newest:"
        echo "its boot failed three times and systemd-boot fell back to this one."
        exit 1
      fi
    '';
  };
}
