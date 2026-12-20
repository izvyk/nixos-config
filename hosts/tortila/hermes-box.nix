{
  lib,
  pkgs,
  inputs,
}:
# One Hermes Agent (https://github.com/NousResearch/hermes-agent) in its own
# box: a function that returns the host-side module for it. Instances are in
# hermes.nix.
#
# The box is the boundary, built like T3 Code's (t3code.nix): own root FS, own
# user namespace (box root is not host root), own network namespace with
# public-internet-only egress (sandbox-net.nix), capped resources. As in
# herdr.nix, the whole container runs with no-new-privileges: the agent can
# leave any unit through its own systemd session (Hermes' cron does), so
# setuid bits must not work anywhere in the box. One box per person: Hermes'
# sign-in admits one owner and every agent under one OS user can read the
# others' files, so people only stay apart in separate boxes.
#
# Inside, Hermes runs as upstream's NixOS module in native mode. Its terminal
# is the box: nix shell / nix-shell through the host's daemon, like the other
# boxes. What an agent builds lands in the shared, world-readable store.
#
# The module runs Hermes in managed mode: `hermes setup`, `hermes config set`
# and `hermes webapp password` refuse to write config.yaml. So the model and
# provider are set here, and the Webapp password comes from the env secret.
#
# Secrets (bot tokens, the Webapp password, API keys) come from agenix:
# secrets/<name>-env.age (and <name>-home.age, see secretFiles), env files.
# agenix decrypts each as a copy into /run/hermes-secrets/<name>/, owned by
# the box's root; that directory is bind-mounted read-only into the box, and
# upstream's activation merges the files into $HERMES_HOME/.env. A changed
# .age restarts the box, which runs that activation again. Without the .age
# files (or with ones not added to git) the box starts with no secrets: no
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
  # URL the host's TLS terminator serves the Webapp at; null: no Webapp.
  publicUrl ? null,
  # Claude Code model alias for the subscription provider.
  model ? "sonnet",
  # The host's journal read-only at /var/log/host-journal: every log line of
  # the host and its Docker containers.
  hostJournal ? false,
  # serviceConfig for container@<name>, merged over the shared limits.
  limits ? { },
}:
let
  hostAddress = "10.233.${toString subnet}.1";
  localAddress = "10.233.${toString subnet}.2";

  uidBase = 1879048192 + subnet * 65536; # 0x70000000 + subnet * 0x10000
  # The box's env files that exist (see the top): env, and home with
  # TELEGRAM_HOME_CHANNEL, the owner's Telegram ID, where "telegram"
  # deliveries (cron results, "send it to me") go. Apart from env so it can be
  # written without env's other values; neither is in the public repo.
  secretFiles = lib.filterAttrs (_: builtins.pathExists) (
    lib.genAttrs [ "env" "home" ] (kind: ../../secrets + "/${name}-${kind}.age")
  );
  hasSecret = secretFiles != { };
  secretDir = "/run/hermes-secrets/${name}";

  box = import ./agent-box.nix { inherit inputs pkgs; };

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
    ]
    ++ lib.optional hostJournal "--bind-ro=/var/log/journal:/var/log/host-journal:idmap";
    bindMounts = lib.optionalAttrs hasSecret {
      "/run/secrets" = {
        hostPath = secretDir;
        isReadOnly = true;
      };
    };

    config =
      { config, ... }:
      {
        imports = [
          box.guest
          inputs.hermes-agent.nixosModules.default
        ];

        system.stateVersion = "26.11";

        services.hermes-agent = {
          enable = true;
          # The hermes CLI in machinectl shells (as hermes, not root).
          addToSystemPackages = true;

          # Deep-merged into config.yaml on every activation: these keys win.
          settings = {
            model = {
              provider = "claude-subscription-directsdk-experimental";
              default = model;
            };
            # Keeps the built-in Anthropic provider from borrowing Claude
            # Code's login (~/.claude/.credentials.json) and calling the API
            # with it: Anthropic's terms don't allow a subscription in
            # third-party apps. Hermes turns this off by itself while the
            # subscription plugin is loaded; when the plugin failed to load,
            # it didn't. A guard against accidents, not against the agent,
            # which can edit config.yaml until the next activation. It
            # doesn't cover CLAUDE_CODE_OAUTH_TOKEN / ANTHROPIC_TOKEN or
            # `hermes auth add anthropic`: none of those go in a box.
            auth.adopt_external_logins = false;
          }
          // lib.optionalAttrs (publicUrl != null) {
            # Behind the TLS terminator on the host, which connects from the
            # host end of the veth: the only way in (sandbox-net.nix).
            webapp = {
              enabled = true;
              host = localAddress;
              port = 9120;
              public_url = publicUrl;
            };
            dashboard.trusted_proxies = [ hostAddress ];
          };

          # From agenix through the bind mount (see the top); never in the store.
          environmentFiles = map (kind: "/run/secrets/${kind}") (lib.attrNames secretFiles);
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

        # Same fixed GID 62 in the box as on the host (hostJournal).
        #   journalctl -D /var/log/host-journal -u <unit>
        users.users.hermes.extraGroups = lib.mkIf hostJournal [ "systemd-journal" ];

        # A writable copy instead of extraPlugins' symlink into the store: Hermes
        # snapshots a provider plugin with copytree, which keeps the store's
        # read-only modes, then can't rename that copy into place (EACCES), and
        # the provider never registers. Back to extraPlugins once
        # NousResearch/hermes-agent#158800 is fixed (PR #160409); that deploy
        # must also rm -rf this copy, or it keeps loading beside the new
        # nix-managed-* link (same for a rollback past this commit).
        system.activationScripts.hermes-claude-subscription =
          let
            dir = "${config.services.hermes-agent.stateDir}/.hermes/plugins/claude-subscription-directsdk";
          in
          lib.stringAfter [ "hermes-agent-setup" ] ''
            rm -rf ${dir}
            cp -rT --no-preserve=mode ${claudeSubscription} ${dir}
            chown -R hermes:hermes ${dir}
          '';
      };
  };

  # A copy, not agenix's usual symlink into its generation directory: the box
  # sees the directory through a bind mount, which wouldn't follow a symlink
  # out of it, and keeps seeing the new file after a redeploy.
  age.secrets = lib.mapAttrs' (
    kind: file:
    lib.nameValuePair "${name}-${kind}" {
      inherit file;
      path = "${secretDir}/${kind}";
      symlink = false;
      owner = toString uidBase;
      group = toString uidBase;
      mode = "0400";
    }
  ) secretFiles;

  systemd.services."container@${name}" = {
    serviceConfig = box.limits // limits;
    preStart = lib.mkAfter box.rootGuard;
    restartTriggers = lib.attrValues secretFiles;
  };

  sandbox.interfaces = [ "ve-${name}" ];
}
