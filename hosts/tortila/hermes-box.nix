{
  lib,
  pkgs,
  inputs,
}:
# One Hermes Agent (https://github.com/NousResearch/hermes-agent) in its own
# box: a function that returns the host-side module for it. Instances are in
# hermes.nix.
#
# The box is built like T3 Code's (t3code.nix): own root FS, own user
# namespace (box root is not host root), own network namespace with
# public-internet-only egress (sandbox-net.nix), capped resources. On top, as
# in herdr.nix, the whole container runs with no-new-privileges: Hermes' cron
# jobs run in the agent user's own systemd session, outside the hardened
# unit, so setuid bits must not work anywhere in the box. One box per person:
# Hermes' sign-in admits one owner and every agent under one OS user can read
# the others' files, so people only stay apart in separate boxes.
#
# Inside, Hermes runs as upstream's NixOS module in native mode, with t3code's
# extra unit hardening layered over upstream's. Its terminal is the box: nix
# shell / nix-shell through the host's daemon, like the other boxes.
#
# The module runs Hermes in managed mode: `hermes setup`, `hermes config set`
# and `hermes webapp password` refuse to write config.yaml. So the model and
# provider are set here, and the Webapp password comes from secrets.env.
#
# Secrets (bot tokens, the Webapp password, API keys) live only in the box, in
# /var/lib/hermes/secrets.env, written once by hand (see hermes.nix). Upstream's
# activation rebuilds $HERMES_HOME/.env from it, so a change needs the box's
# activation to run again: restart the container, not just the unit.
{
  name,
  # 10.233.<subnet>.1 is the host end of the veth, .2 the box.
  subnet,
  # Address the Webapp's sign-in builds its callback on; null: none yet.
  publicUrl ? null,
  # Claude Code model alias for the subscription provider.
  model ? "sonnet",
  # Push the host's journal into the box (systemd-journal-upload →
  # systemd-journal-remote). It sees every log line of the host.
  hostJournal ? false,
  # serviceConfig for container@<name>, merged over the shared limits.
  limits ? { },
}:
let
  hostAddress = "10.233.${toString subnet}.1";
  localAddress = "10.233.${toString subnet}.2";
  journalPort = 19532;
  stateDir = "/var/lib/hermes"; # upstream's default
  hermesHome = "${stateDir}/.hermes";

  box = import ./agent-box.nix { inherit inputs pkgs; };
  upstream = import "${inputs.hermes-agent}/nix/moduleCommon.nix" { inherit lib; };

  # Runs the provider on a Claude Pro/Max subscription through the unmodified
  # Claude Code CLI (official plugin, pinned to the catalog's reviewed rev).
  claudeSubscription = pkgs.runCommand "claude-subscription-directsdk" { } ''
    cp -r ${
      pkgs.fetchFromGitHub {
        owner = "NousResearch";
        repo = "hermes-official-plugins";
        rev = "6e95f2cbbd02617fecf21ffdd85e635cf18b7887";
        hash = "sha256-DCCEXk/jbvXFOikUsD9KPXn4gBXwVXI2VyxIRhcu3+M=";
      }
    }/claude-subscription-directsdk $out
  '';

  # Upstream's activation runs as root and chowns, chmods and writes paths the
  # agent user can replace (stateDir is the agent's). A symlink there would
  # turn that into root writing wherever it points. Remove any before upstream
  # runs. Only closes the gap at boot: during a deploy the agent keeps running
  # and could race it, which leaves root in the box, still inside its user
  # namespace and network rules.
  agentWritable = [
    hermesHome
    "${stateDir}/home"
    "${stateDir}/workspace"
    "${stateDir}/secrets.env"
    "${hermesHome}/.env"
    "${hermesHome}/.managed"
    "${hermesHome}/config.yaml"
    "${hermesHome}/auth.json"
  ]
  ++ map (d: "${hermesHome}/${d}") upstream.stateSubdirs;
in
{
  containers.${name} = {
    autoStart = true;
    privateUsers = "pick";
    privateNetwork = true;
    inherit hostAddress localAddress;
    extraFlags = [ "--no-new-privileges=yes" ];

    config = {
      imports = [
        box.guest
        inputs.hermes-agent.nixosModules.default
      ];

      system.stateVersion = "26.11";

      services.hermes-agent = {
        enable = true;
        # `hermes` in a login shell talks to the service's HERMES_HOME.
        addToSystemPackages = true;

        # Deep-merged into config.yaml on every activation: these keys win.
        settings = {
          model = {
            provider = "claude-subscription-directsdk-experimental";
            default = model;
          };
          webapp = {
            enabled = true;
            # The box's own address (plus Hermes' loopback companion): the
            # box has no other interface anyone could reach.
            host = localAddress;
            port = 9120;
          }
          // lib.optionalAttrs (publicUrl != null) { public_url = publicUrl; };
          # The TLS terminator (Tailscale Serve, cloudflared) runs on the host
          # and connects from the host end of the veth.
          dashboard.trusted_proxies = [ hostAddress ];
          terminal.backend = "local";
        };

        extraPlugins = [ claudeSubscription ];

        # Written by hand, never in the store (see the top).
        environmentFiles = [ "${stateDir}/secrets.env" ];
        # Not secret; written to $HERMES_HOME/.env.
        environment.NIX_PATH = lib.concatStringsSep ":" box.nixPath;

        # On the agent's PATH, on top of what the module brings. claude: the
        # subscription provider drives Claude Code.
        extraPackages = with pkgs; [
          nix
          git
          gh
          openssh
          unstable.claude-code
          jq
          ripgrep
          ffmpeg
        ];
      };

      # t3code's second layer over upstream's NoNewPrivileges, ProtectSystem
      # and PrivateTmp. Chrome's sandbox (Hermes' browser tool) needs user/pid/
      # net namespaces and chroot; the JITs rule out MemoryDenyWriteExecute.
      systemd.services.hermes-agent.serviceConfig = {
        PrivateDevices = true;
        ProtectKernelLogs = true;
        LockPersonality = true;
        RestrictNamespaces = "user pid net";
        RestrictAddressFamilies = [
          "AF_UNIX"
          "AF_INET"
          "AF_INET6"
          "AF_NETLINK"
        ];
        SystemCallArchitectures = "native";
        SystemCallFilter = [
          "@system-service"
          "chroot"
        ];
        # Fail odd syscalls of arbitrary dev tooling instead of killing it.
        SystemCallErrorNumber = "EPERM";
      };

      system.activationScripts.hermes-agent-symlink-guard = ''
        for p in ${lib.escapeShellArgs agentWritable}; do
          if [ -L "$p" ]; then
            echo "hermes: removing symlink $p before setup runs as root" >&2
            rm -f "$p"
          fi
        done
      '';
      system.activationScripts.hermes-agent-setup.deps = [ "hermes-agent-symlink-guard" ];

      # Receives the host's journal (hostJournal). HTTP only (nixpkgs'
      # systemd has no GnuTLS): fine on the veth. The first upload may bring
      # the whole history, so cap what the box keeps.
      #   journalctl -D /var/log/journal/remote -u <unit>
      services.journald.remote = lib.mkIf hostJournal {
        enable = true;
        port = journalPort;
        settings.Remote.MaxUse = "2G";
      };
      users.users.hermes.extraGroups = lib.mkIf hostJournal [ "systemd-journal-remote" ];
    };
  };

  # Host side: push the journal into the box. The box can't reach the host,
  # so it can't pull anything else.
  services.journald.upload = lib.mkIf hostJournal {
    enable = true;
    settings.Upload.URL = "http://${localAddress}:${toString journalPort}";
  };

  systemd.services."container@${name}" = {
    serviceConfig = box.limits // limits;
    preStart = lib.mkAfter box.rootGuard;
  };

  sandbox.interfaces = [ "ve-${name}" ];
}
