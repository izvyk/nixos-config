{ config, inputs, ... }:
# Casting filter for a friend (an actor): a reader account joins his shared
# Telegram folder and the castings that may fit him come from his bot.
# Service, hardening and egress allowlist (Telegram + Haimaker only) live in
# the module: github:izvyk/telegram-acting-filter-bot. His profile is his own:
# he writes it with /profile in the bot.
#
# One-time setup:
#   1. agenix -e casting-filter-env.age (in secrets/):
#        TG_API_ID=…  TG_API_HASH=…   (my.telegram.org)
#        BOT_TOKEN=…                  (@BotFather)
#        LLM_API_KEY=…                (app.haimaker.ai)
#        OWNER_ID=…                   (his numeric Telegram id, @userinfobot)
#   2. Deploy, then `doas casting-filter-login` with the reader account.
#      (Fallback: his own account; he reads the code out to you, never
#      forwarded through Telegram.)
#   3. He sends the bot /start, /profile and the link to his folder
#      (Folders → his folder → Share folder).
#   journalctl -u casting-filter -f
{
  imports = [ inputs.casting-filter.nixosModules.default ];

  age.secrets.casting-filter-env.file = ../../secrets/casting-filter-env.age;

  services.casting-filter = {
    enable = true;
    environmentFile = config.age.secrets.casting-filter-env.path;
  };
}
