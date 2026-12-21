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
# Master older than the deployed commit is refused (a force-push to an old
# signed commit); undo changes with a revert commit.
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
      # ssh-keygen: Nix checks the commit signature (verifyCommit) through
      # git, which calls it. A service's PATH doesn't have it otherwise.
      openssh
      util-linux # flock
      config.nix.package
      config.systemd.package
    ];
    text = ''
      mode=$1 # push | nightly | now
      state=/var/lib/auto-deploy
      exec 9>"$state/lock"
      if ! flock -n 9; then
        echo "Another deploy is running; waiting for it."
        flock 9
      fi

      # The kernel, initrd and modules of the running generation differ from
      # the booted ones: only a reboot applies them. In 2 minutes, not now:
      # an alert for a failed run (alert@, started once this unit fails)
      # would be dropped by a shutdown that is already under way.
      reboot_if_needed() {
        local booted current
        booted=$(readlink -f /run/booted-system/{initrd,kernel,kernel-modules})
        current=$(readlink -f /run/current-system/{initrd,kernel,kernel-modules})
        [ "$booted" = "$current" ] && return 0
        # .service: the btrfs-scrub@ timers are always active.
        if [ -n "$(systemctl list-units --state=active --no-legend 'btrfs-scrub@*.service')" ]; then
          echo "New kernel waits for a reboot, but a scrub is running; next night."
          return 0
        fi
        echo "Rebooting into the new kernel in 2 minutes."
        systemctl reboot --when=+2min
      }

      deploy() {
        local master src meta origin owner repo ref chan modified new
        if ! master=$(git ls-remote --exit-code ${config.upd.repo} refs/heads/master | cut -f1); then
          echo "GitHub unreachable, or no master there."
          # Quiet every 5 minutes; the nightly run fails (alerts) once a day.
          [ "$mode" = push ] && return 0
          return 1
        fi
        if [ "$mode" = push ] && [ "$master" = "$(cat "$state/tried" 2>/dev/null)" ]; then
          return 0
        fi

        src="${config.upd.flake}&rev=$master"
        # Fetches master and checks the signature on it.
        meta=$(nix flake metadata --json "$src")
        # From here on a failure isn't retried every 5 minutes: a commit
        # that doesn't build waits for a new one or the night.
        echo "$master" >"$state/tried"

        # No going back to an older commit: the signature says who wrote it,
        # not that it's the latest. Someone with write access to the GitHub
        # repo could force-push master to an old signed commit (say, from
        # before a security fix). lastModified is the committer date, which
        # the signature covers. To undo a change, commit a revert. To allow
        # an older one on purpose: doas rm /var/lib/auto-deploy/modified
        modified=$(jq -er .lastModified <<<"$meta")
        if [ "$modified" -lt "$(cat "$state/modified" 2>/dev/null || echo 0)" ]; then
          echo "master $master (committed $(date -d "@$modified")) is older than the deployed commit: refused."
          return 1
        fi

        origin=$(jq -er '.locks.nodes."nixpkgs-stable".original
          | select(.type == "github") | "\(.owner) \(.repo) \(.ref)"' <<<"$meta")
        read -r owner repo ref <<<"$origin"
        chan=$(git ls-remote --exit-code "https://github.com/$owner/$repo" "refs/heads/$ref" | cut -f1)

        if [ "$mode" != push ] && [ "$master $chan" = "$(cat "$state/deployed" 2>/dev/null)" ]; then
          # Only `upd` puts a running system that differs (a rollback, a
          # boot that fell back) back on the deployed one. At night that
          # would switch into a generation that failed to boot, every night.
          if [ "$mode" = nightly ] ||
            [ "$(readlink -f /run/current-system)" = "$(readlink -f "$state/result")" ]; then
            echo "Up to date: master $master, $ref $chan."
            return 0
          fi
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
        echo "$modified" >"$state/modified"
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
    environment = {
      HOME = "/root";
      # A stalled HTTPS transfer (under 1 KB/s for a minute) fails git
      # instead of hanging.
      GIT_HTTP_LOW_SPEED_LIMIT = "1000";
      GIT_HTTP_LOW_SPEED_TIME = "60";
    };
    serviceConfig = {
      Type = "oneshot";
      # A oneshot has no start timeout by default: one hung run would hold
      # the lock and block every later deploy and the nightly reboot, with
      # no alert. A timeout counts as a failure (alert); the switch itself
      # runs in its own unit, so killing this one mid-switch is safe.
      TimeoutStartSec = "3h";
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

  # Alerts when this boot isn't the newest generation: usually systemd-boot
  # gave up on it after three failed boots (boot counting) and fell back.
  # Only at boot: after a switch, current and booted differ anyway.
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
        echo "most likely it failed to boot three times and systemd-boot fell back to"
        echo "this one (or its bootloader install failed, e.g. a full ESP)."
        echo "Check: doas bootctl list"
        exit 1
      fi
    '';
  };
}
