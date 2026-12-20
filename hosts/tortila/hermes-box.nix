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
# provider are set here, and the Webapp password comes from the env secret.
#
# Secrets (bot tokens, the Webapp password, API keys) come from agenix:
# secrets/<name>-env.age, an env file. agenix decrypts it as a copy into
# /run/hermes-secrets/<name>/, owned by the box's root; that directory is
# bind-mounted read-only into the box, and upstream's activation merges the
# file into $HERMES_HOME/.env. A changed .age restarts the box, which runs that
# activation again. Without the .age file the box starts with no secrets: no
# bot, no Webapp sign-in.
#
# For that owner to be known, the box's UID range is fixed instead of
# privateUsers = "pick": box root is host UID uidBase. The bases sit above the
# range nspawn picks from (UIDs 0x00080000-0x6FFFFFFF), so they can't collide
# with the other boxes. pick implies --private-users-ownership=auto, a fixed
# base implies off; so map is set explicitly: box files on disk keep their own
# UIDs (0..65535) and nspawn maps them with idmap, as it did under pick. No
# chown, and a start fails loudly where idmap is unavailable instead of
# silently chowning the tree.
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

  uidBase = 1879048192 + subnet * 65536; # 0x70000000 + subnet * 0x10000
  secretFile = ../../secrets + "/${name}-env.age";
  hasSecret = builtins.pathExists secretFile;
  secretDir = "/run/hermes-secrets/${name}";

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
    privateUsers = uidBase;
    privateNetwork = true;
    inherit hostAddress localAddress;
    extraFlags = [
      "--no-new-privileges=yes"
      "--private-users-ownership=map"
    ];
    bindMounts = lib.optionalAttrs hasSecret {
      "/run/secrets" = {
        hostPath = secretDir;
        isReadOnly = true;
      };
    };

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

        # From agenix through the bind mount (see the top); never in the store.
        # secrets.env: the hand-written file of the first setup, until each box
        # has its .age. A missing file is only a warning.
        environmentFiles = [ "${stateDir}/secrets.env" ] ++ lib.optional hasSecret "/run/secrets/env";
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
  # One box only: there is a single upload unit.
  services.journald.upload = lib.mkIf hostJournal {
    enable = true;
    settings.Upload.URL = "http://${localAddress}:${toString journalPort}";
  };
  # Follows the box: a box restart (any deploy that changes it) stops the
  # upload cleanly instead of resetting its connection, which fails the unit
  # and alerts; it starts again with the box once journal-remote accepts.
  # The cursor is saved (--save-state), so nothing is sent twice.
  systemd.services.systemd-journal-upload = lib.mkIf hostJournal {
    bindsTo = [ "container@${name}.service" ];
    after = [ "container@${name}.service" ];
    wantedBy = [ "container@${name}.service" ];
    preStart = ''
      for _ in $(seq 60); do
        if (exec 3<>/dev/tcp/${localAddress}/${toString journalPort}) 2>/dev/null; then
          exit 0
        fi
        sleep 1
      done
      echo "journal-remote in ${name} not reachable after 60 s" >&2
      exit 1
    '';
  };

  # A copy, not agenix's usual symlink into its generation directory: the box
  # sees the directory through a bind mount, which wouldn't follow a symlink
  # out of it, and keeps seeing the new file after a redeploy.
  age.secrets = lib.optionalAttrs hasSecret {
    "${name}-env" = {
      file = secretFile;
      path = "${secretDir}/env";
      symlink = false;
      owner = toString uidBase;
      group = toString uidBase;
      mode = "0400";
    };
  };

  systemd.services."container@${name}" = {
    serviceConfig = box.limits // limits;
    preStart = lib.mkAfter box.rootGuard;
    restartTriggers = lib.optional hasSecret secretFile;
    # agenix-chown.service exists only with sysusers or userborn: agenix then
    # chowns in a unit, which a restart during a switch could otherwise race.
    after = [ "agenix-chown.service" ];
  };

  sandbox.interfaces = [ "ve-${name}" ];
}
