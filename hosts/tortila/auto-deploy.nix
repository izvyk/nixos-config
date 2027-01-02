# Auto-deploy: tortila follows GitHub master by itself, with nixpkgs-stable
# at its channel's current head. Only a tip that Philipp approved: signed
# with the git signing key, or a pull request he merged on GitHub (from the
# phone, say; ownerMerge below).
#
#   every 5 min   master moved → build that commit and switch.
#   04:30         anything moved (master or the channel) → build and switch;
#                 then, if the running kernel, initrd or kernel modules
#                 aren't the booted ones any more, reboot. Postponed to the
#                 next night while a btrfs scrub runs.
#
# So whoever takes over his GitHub account, or a token of his that can merge,
# has root here. So does whoever can push to master: GitHub makes a test merge
# of every open pull request, signed by GitHub and with him as the author if
# he opened it, and pushing that one may pass for his merge. A deploy key with
# write access can: it counts as him and bypassed the ruleset on master
# (1.1.2027). So agents get no key or token for this repo at all, only an
# account of their own that opens pull requests from a fork (hermes.nix).
# buratino's upd knows nothing of merges: it still wants a signed tip.
#
# A switch after which tortila is off the tailnet or can't reach GitHub is
# taken back (online below). That doesn't see everything: a firewall that
# shuts port 22, for one.
#
# nixpkgs-stable runs ahead of the flake.lock in git: the channel head goes
# in with --override-input (the inputs that follow it follow along), so
# security fixes land within a day without a commit. Trust is the same as
# for `nix flake update` in updf: the branch named in the approved flake.nix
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
# A new master commit is announced on Telegram before it is built, so that a
# merge Philipp didn't make doesn't go unnoticed. A failure alerts through
# alert@ (monitoring.nix). A master commit that fails is not retried every 5
# minutes, only at night.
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

  # Is this commit a pull request that Philipp merged on GitHub?
  # Exit status: 0 yes, 1 no, 2 can't tell (GitHub's API didn't answer).
  #
  # "Merged by" alone isn't enough: GitHub also calls a pull request merged
  # when its commits reach master by a push, and a deploy key's push may
  # count as that of whoever added the key. So the commit itself must be a
  # merge made on GitHub: signed by GitHub, with Philipp as its author. A
  # squash has the pull request's author, a rebase no commit of its own:
  # "Create a merge commit" is the only way that works here.
  ownerMerge = pkgs.writeShellApplication {
    name = "owner-merge";
    runtimeInputs = with pkgs; [
      coreutils
      curl
      jq
    ];
    text = ''
      sha=$1
      # Numbers, not names: a name can be given up and taken by someone else.
      owner=48806667 # izvyk
      repo=1226463318 # izvyk/nixos-config
      webflow=19864447 # web-flow, GitHub's own committer
      api() {
        local out
        out=$(curl -sS --fail -m 20 --retry 2 -H "Accept: application/vnd.github+json" \
          "https://api.github.com/repositories/$repo/$1") || return 1
        # jq takes nothing at all for a valid answer.
        [ -n "$out" ] && printf '%s\n' "$out"
      }

      # Under set -e a jq that says "false" and one that can't parse look
      # alike: the answers are read as words.
      commit=$(api "commits/$sha") || exit 2
      head=$(jq -r --arg sha "$sha" --argjson owner "$owner" --argjson webflow "$webflow" '
        if .sha == $sha
          and (.parents | length) == 2
          and .commit.verification.verified == true
          and .committer.id == $webflow
          and .author.id == $owner
        then .parents[1].sha else "no" end' <<<"$commit") || exit 2
      if [ "$head" = no ]; then
        echo "$sha is not a merge commit made by the owner on GitHub."
        exit 1
      fi

      # GitHub may need a moment to connect a fresh merge to its pull request.
      for wait in 0 15 30; do
        sleep "$wait"
        pulls=$(api "commits/$sha/pulls") || exit 2
        numbers=$(jq -r '.[].number' <<<"$pulls") || exit 2
        for n in $numbers; do
          pull=$(api "pulls/$n") || exit 2
          ok=$(jq -r --arg sha "$sha" --arg head "$head" --argjson owner "$owner" --argjson repo "$repo" '
            .merged == true
              and .merge_commit_sha == $sha
              and .merged_by.id == $owner
              and .head.sha == $head
              and .base.ref == "master"
              and .base.repo.id == $repo' <<<"$pull") || exit 2
          if [ "$ok" = true ]; then
            echo "$sha: pull request #$n, merged by the owner."
            exit 0
          fi
        done
      done
      echo "$sha: no pull request that the owner merged into master."
      exit 1
    '';
  };

  deploy = pkgs.writeShellApplication {
    name = "auto-deploy";
    runtimeInputs = with pkgs; [
      config.services.tailscale.package
      coreutils
      gitMinimal
      jq
      # ssh-keygen: Nix checks the commit signature (verifyCommit) through
      # git, which calls it. A service's PATH doesn't have it otherwise.
      openssh
      ownerMerge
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

      # Whether Philipp approved the commit: 0 yes, 1 no, 2 can't tell now.
      # Kept once known, so that a night without GitHub's API is no failure.
      approved() {
        [ "$1" = "$(cat "$state/approved" 2>/dev/null)" ] && return 0
        local rc=0
        # The commit is in the cache by now: this fails on the signature only.
        if nix flake metadata --json "${config.upd.flake}&rev=$1" >/dev/null 2>&1; then
          echo "$1: signed with the git signing key."
        else
          owner-merge "$1" || rc=$?
          [ "$rc" = 0 ] || [ "$rc" = 1 ] || rc=2
        fi
        [ "$rc" = 0 ] && echo "$1" >"$state/approved"
        return "$rc"
      }

      # On the tailnet (the only way in) and able to reach GitHub (the only
      # way to deploy a fix).
      online() {
        [ "$(timeout 10 tailscale status --json 2>/dev/null |
          jq -r '.BackendState == "Running" and .Self.Online == true' 2>/dev/null)" = true ] &&
          timeout 20 git ls-remote --exit-code ${config.upd.repo} refs/heads/master >/dev/null 2>&1
      }
      # The same, given 5 minutes to come back.
      online_soon() {
        local end=$((SECONDS + 300))
        until online; do
          [ "$SECONDS" -lt "$end" ] || return 1
          sleep 10
        done
      }

      activate() {
        # Activates in its own unit, so this service being restarted or
        # stopped by the switch can't cut it short.
        ${config.system.build.nixos-rebuild}/bin/nixos-rebuild --no-reexec switch --store-path "$1"
      }

      deploy() {
        local master src meta origin owner repo ref chan modified new old rc was_online
        if ! master=$(git ls-remote --exit-code ${config.upd.repo} refs/heads/master | cut -f1); then
          echo "GitHub unreachable, or no master there."
          # Quiet every 5 minutes; the nightly run fails (alerts) once a day.
          [ "$mode" = push ] && return 0
          return 1
        fi
        if [ "$mode" = push ] && [ "$master" = "$(cat "$state/tried" 2>/dev/null)" ]; then
          return 0
        fi

        # Fetched without a check; nothing of it is built before approved().
        # The hash pins the content.
        src="git+${config.upd.repo}?ref=master&shallow=1&rev=$master"
        meta=$(nix flake metadata --json "$src")
        rc=0
        approved "$master" || rc=$?
        if [ "$rc" = 2 ]; then
          echo "Can't check who approved master $master: not deploying it now."
          [ "$mode" = push ] && return 0
          return 1
        fi
        # From here on a failure isn't retried every 5 minutes: a commit
        # that doesn't build waits for a new one or the night.
        echo "$master" >"$state/tried"
        if [ "$rc" != 0 ]; then
          echo "master $master is neither signed with the git signing key nor a pull request merged by the owner: refused."
          return 1
        fi

        # No going back to an older commit: the signature says who wrote it,
        # not that it's the latest. Someone with write access to the GitHub
        # repo could force-push master to an old signed commit (say, from
        # before a security fix). lastModified is the committer date, which
        # the signature (or GitHub's, on a merge) covers. To undo a change,
        # commit a revert. To allow an older one on purpose:
        # doas rm /var/lib/auto-deploy/modified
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

        # Taken back before: again only by hand (upd), or with a new commit.
        # Not with a newer channel, which may not be what broke it: that
        # would cut tortila off every night. A failure, as a reminder.
        if [ "$mode" != now ] && [ "$master" = "$(cat "$state/bad" 2>/dev/null)" ]; then
          echo "master $master cut tortila off before: not trying it again by itself."
          return 1
        fi

        if [ "$master" != "$(cut -d' ' -f1 "$state/deployed" 2>/dev/null)" ]; then
          # From the running system: a new one can't keep it from being sent.
          /run/current-system/sw/bin/tortila-alert "Deploying ${config.upd.repo}/commit/$master" ||
            echo "Couldn't announce the deploy."
        fi

        echo "Building master $master with $ref $chan."
        nix build --out-link "$state/result" \
          "$src#nixosConfigurations.${host}.config.system.build.toplevel" \
          --override-input nixpkgs-stable "github:$owner/$repo/$chan"
        new=$(readlink -f "$state/result")
        if [ "$new" != "$(readlink -f /run/current-system)" ]; then
          old=$(readlink -f /run/current-system)
          # Offline already: then being offline afterwards says nothing.
          was_online=1
          online || was_online=0
          rc=0
          activate "$new" || rc=$?
          if [ "$was_online" = 1 ] && ! online_soon; then
            echo "$master" >"$state/bad"
            echo "Off the tailnet or the internet for 5 minutes after the switch: back to $old."
            activate "$old" || echo "Switching back reported errors."
            if online_soon; then echo "Online again."; else echo "Still offline."; fi
            return 1
          fi
          # A unit that failed to start, for one.
          [ "$rc" = 0 ] || return "$rc"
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
    description = "Deploy approved master (%i)";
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
