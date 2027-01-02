{
  lib,
  pkgs,
  inputs,
  tailnet,
  cloudflare-domain,
  ...
}:
# The Hermes boxes (hermes-box.nix): one per person.
#
#   hermes-phil  Philipp's: reads this host's logs, prepares nixos-config
#                changes as pull requests (never deploys: tortila takes only
#                what Philipp signed or merged, auto-deploy.nix). Reached over
#                the tailnet as svc:hermes-app (network.nix).
#   hermes-i, hermes-a, hermes-l
#                The family's, by first letters: dad, mom, sister.
#                Telegram, and for those in webBoxes below the Webapp at
#                https://hermes.<cloudflare-domain> with Google sign-in
#                (hermes-web.nix).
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
#          HERMES_DASHBOARD_BASIC_AUTH_USERNAME=<name>          # hermes-phil's
#          HERMES_DASHBOARD_BASIC_AUTH_PASSWORD=<password>      # Webapp only;
#          HERMES_DASHBOARD_BASIC_AUTH_SECRET=<openssl rand -base64 32>
#            (never in a webBoxes box: a second sign-in next to Google)
#          TELEGRAM_BOT_TOKEN=<a bot of this box's own: one bot, one gateway>
#          TELEGRAM_ALLOWED_USERS=<telegram id>
#        agenix -e secrets/<box>-home.age
#          TELEGRAM_HOME_CHANNEL=<the owner's telegram id>
#   2. As root on tortila: machinectl shell hermes@<box>, then
#        claude auth login
# For hermes-phil also, as hermes, to open pull requests for nixos-config:
#   gh auth login --hostname github.com --git-protocol https --web
#     (enter the code signed in as ne-tak-li, the agents' own account, never
#     as izvyk: that would give the box Philipp's account)
#   gh auth setup-git
#   gh repo fork izvyk/nixos-config --clone=false
#   git clone https://github.com/izvyk/nixos-config.git ~/workspace/nixos-config
#   git -C ~/workspace/nixos-config remote add fork \
#     https://github.com/ne-tak-li/nixos-config.git
# No deploy key: it could push to master, i.e. deploy (auto-deploy.nix). And
# don't make ne-tak-li a collaborator: that always comes with write access.
let
  # Boxes with a Webapp at https://hermes.<cloudflare-domain>. Who lands in
  # which is in secrets/hermes-web-users.age (hermes-web.nix): this repo is
  # public, the family's emails stay out of it. In Cloudflare each email also
  # goes into the Access policy "Hermes", and each box needs a SaaS app of
  # its own with a policy of only its owner's emails (clientIds in
  # hermes-web.nix; the build fails without it).
  webBoxes = [
    "hermes-i"
    "hermes-l"
  ];
  webHost = "hermes.${cloudflare-domain}";

  mkBox =
    args:
    import ./hermes-box.nix { inherit lib pkgs inputs; } (
      lib.optionalAttrs (lib.elem args.name webBoxes) {
        publicUrl = "https://${webHost}";
      }
      // args
    );

  # Each family box on its own, lower cap; like every box's, a ceiling, not a
  # reservation.
  family = {
    MemoryHigh = "20%";
    MemoryMax = "25%";
  };
in
{
  imports = [
    (import ./hermes-web.nix {
      boxes = webBoxes;
      hostname = webHost;
    })
  ];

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
