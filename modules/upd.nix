# `upd`: build this host's configuration from GitHub master, show what
# changes, then ask: [s]witch now, [b]oot it next time, [r]eboot into it, or
# nothing.
#
# Only pushed commits signed with the git signing key can be deployed: Nix
# checks the signature on master before building, so a commit that someone
# else with write access to the GitHub repo pushes is refused.
#
# The build runs as you, through nh (nom
# build log, package diff against the running system); doas is only for
# activating. nixos-rebuild activates in its own systemd unit, so a switch
# that takes down the GNOME session (and this terminal) still finishes.
#
# With upd.autoDeploy (tortila) it only starts auto-deploy@now and shows
# its log: the same build the timers make, so a manual deploy doesn't run
# a different nixpkgs-stable.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  # id_ed25519_sk_git_signing.pub (FIDO key, gpg.format ssh).
  signingKey = "AAAAGnNrLXNzaC1lZDI1NTE5QG9wZW5zc2guY29tAAAAIJgHi3/E7FNJhIViINXRt4zC/T+6TGDUvDu9BDnw7Is1AAAABHNzaDo=";
  repo = "https://github.com/izvyk/nixos-config";
  # shallow: only the tip commit, no history.
  flake =
    "git+${repo}?ref=master&shallow=1"
    + "&verifyCommit=1&keytype=ssh-ed25519-sk&publicKey=${lib.escapeURL signingKey}";
  # --no-reexec: the system is already built, and re-executing a newer
  # nixos-rebuild would look for <nixpkgs> in NIX_PATH, which doas clears.
  nixos-rebuild = "${config.system.build.nixos-rebuild}/bin/nixos-rebuild --no-reexec";
  systemctl = "${config.systemd.package}/bin/systemctl";
in
{
  # For hosts/tortila/auto-deploy.nix, which deploys the same source.
  options.upd = {
    repo = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
      default = repo;
      description = "The config repo on GitHub (https, anonymous).";
    };
    flake = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
      default = flake;
      description = "Flake URL of master, refused unless the tip is signed with the git signing key.";
    };
    autoDeploy = lib.mkEnableOption "upd as a front end to auto-deploy@now (hosts/tortila/auto-deploy.nix)";
  };

  config = {
    # verifyCommit in the flake URL above.
    nix.settings.experimental-features = [ "verified-fetches" ];

    # NixOS builds fish completions from man pages as one derivation per
    # package (~130 builds per update) and from every man section, so they
    # mostly cover C functions. fish_update_completions does the same from
    # command man pages in ~5 s; upd runs it after deploying.
    programs.fish.generateCompletions = false;

    environment.systemPackages = [
      (pkgs.writeShellApplication {
        name = "upd";
        runtimeInputs = [
          pkgs.coreutils
          config.systemd.package # journalctl
          pkgs.nh
          config.nix.package
        ];
        text = ''
          # fish completions from the man pages of the running system (see
          # generateCompletions above). After [b]oot or [r]eboot, the next upd
          # finds the new generation running and refreshes then.
          refresh_completions() {
            ${lib.optionalString config.programs.fish.enable ''
              echo "Updating fish completions..."
              ${config.programs.fish.package}/bin/fish -c fish_update_completions >/dev/null 2>&1 || true
            ''}
            :
          }

          ${
            if config.upd.autoDeploy then
              ''
                # The log as it happens; journald lets wheel read it.
                journalctl -f -n0 -o cat -u auto-deploy@now &
                log=$!
                # A second for the last lines to arrive before it stops.
                trap 'sleep 1; kill "$log"' EXIT
                doas ${systemctl} start auto-deploy@now
                refresh_completions
              ''
            else
              ''
                tmp=$(mktemp -d)
                trap 'rm -rf "$tmp"' EXIT
                # --refresh: fetch master now instead of reusing a cached copy.
                nh os build ${lib.escapeShellArg flake} -o "$tmp/result" -- --refresh
                new=$(readlink -f "$tmp/result")
                current=$(readlink -f /run/current-system)

                if [ "$(readlink -f "$new/kernel")" != "$(readlink -f /run/booted-system/kernel)" ]; then
                  echo "New kernel: it takes effect after a reboot. Don't hibernate before that."
                fi
                if [ "$new" = "$current" ]; then
                  echo "Already running this generation."
                  refresh_completions
                  exit 0
                fi
                if [ -e "$new/sw/bin/gnome-shell" ] \
                  && [ "$(readlink -f "$new/sw/bin/gnome-shell")" != "$(readlink -f "$current/sw/bin/gnome-shell")" ]; then
                  echo "GNOME Shell changed: a switch may end the session, boot is safer."
                fi

                read -rp "[s]witch, [b]oot, [r]eboot into it, or [N]othing? " answer
                case "$answer" in
                  s)
                    doas ${nixos-rebuild} switch --store-path "$new"
                    refresh_completions
                    ;;
                  b) doas ${nixos-rebuild} boot --store-path "$new" ;;
                  r)
                    doas ${nixos-rebuild} boot --store-path "$new"
                    # Through GNOME, so that apps hear of it and save their
                    # state (kitty its windows); systemctl reboot kills them.
                    if [ "''${XDG_CURRENT_DESKTOP:-}" = GNOME ]; then
                      gnome-session-quit --reboot
                    else
                      doas ${systemctl} reboot
                    fi
                    ;;
                  *) echo "Nothing changed." ;;
                esac
              ''
          }
        '';
      })
    ];
  };
}
