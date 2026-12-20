{
  lib,
  pkgs,
  inputs,
  tailnet,
  ...
}:
# The Hermes boxes (hermes-box.nix): one per person.
#
#   hermes-phil  Philipp's: reads this host's logs, prepares nixos-config
#                changes on branches (never deploys: tortila takes only master
#                signed with the FIDO key, auto-deploy.nix). Reached over the
#                tailnet as svc:hermes-app (network.nix).
#   hermes-i, hermes-a, hermes-l
#                The family's, by first letters: dad, mom, sister.
#                No ingress yet (Cloudflare with Google sign-in comes
#                later); Telegram works without one.
#
# All run on Philipp's Claude subscription for now, for his own tests:
# Anthropic's terms allow it for its owner in Claude Code, not on behalf of
# others. The family boxes move to an API key with a spend limit before
# anyone but Philipp uses them, and their Claude login goes: the agent can
# read it, and it takes orders from Telegram and from any web page it reads.
#
# One-time setup of a box:
#   1. Its secrets, an env file encrypted for tortila (secrets/secrets.nix),
#      committed like any other secret; the deploy restarts the box with it:
#        agenix -e secrets/<box>-env.age
#          HERMES_DASHBOARD_BASIC_AUTH_USERNAME=<name>          # boxes with a
#          HERMES_DASHBOARD_BASIC_AUTH_PASSWORD=<password>      # Webapp only
#          HERMES_DASHBOARD_BASIC_AUTH_SECRET=<openssl rand -base64 32>
#          TELEGRAM_BOT_TOKEN=<a bot of this box's own: one bot, one gateway>
#          TELEGRAM_ALLOWED_USERS=<telegram id>
#   2. As root on tortila: machinectl shell hermes@<box>, then
#        claude auth login
# For hermes-phil also, as hermes: ssh-keygen -t ed25519 (→ deploy key with
# write access on GitHub; protect master there) and
#   git clone git@github.com:izvyk/nixos-config.git ~/workspace/nixos-config
let
  mkBox = import ./hermes-box.nix { inherit lib pkgs inputs; };

  # Each family box on its own, lower cap; like every box's, a ceiling, not a
  # reservation.
  family = {
    MemoryHigh = "20%";
    MemoryMax = "25%";
  };
in
{
  config = lib.mkMerge [
    (mkBox {
      name = "hermes-phil";
      subnet = 3;
      publicUrl = "https://hermes-app.${tailnet}";
      model = "opus";
      hostJournal = true;
    })
    (mkBox {
      name = "hermes-i";
      model = "opus";
      subnet = 4;
      limits = family;
    })
    (mkBox {
      name = "hermes-a";
      subnet = 5;
      limits = family;
    })
    (mkBox {
      name = "hermes-l";
      subnet = 6;
      limits = family;
    })
  ];
}
