{ config, inputs, lib, ... }:
# Casting filter for a friend (an actor): a reader account reads the chats
# on the bot's own list and the castings that may fit him come from his bot.
# Service, hardening and egress allowlist (Telegram + Haimaker only) live in
# the module: github:izvyk/telegram-acting-filter-bot. His profile is his own:
# he writes it with /profile in the bot.
#
# Setup is in the bot's README. Here the secrets live in
# `agenix -e casting-filter-env.age` (in secrets/). Logs:
#   journalctl -u casting-filter -f
{
  imports = [ inputs.casting-filter.nixosModules.default ];

  age.secrets.casting-filter-env.file = ../../secrets/casting-filter-env.age;
  # OWNER_ID=<his id> alone, read after the env file, so it wins over the
  # one there (EnvironmentFile below). Separate because the env file only
  # decrypts on tortila; fold it back in with `doas agenix -e` there.
  age.secrets.casting-filter-owner.file = ../../secrets/casting-filter-owner.age;

  services.casting-filter = {
    enable = true;
    environmentFile = config.age.secrets.casting-filter-env.path;
    # The module's default is max: too dear for ~170 chats and two profiles,
    # and it makes a poll take minutes.
    settings.LLM_REASONING_EFFORT = "medium";
    # For a while: cheaper models judge every post too, only into the log,
    # to pick a replacement (journalctl -u casting-filter | grep shadow).
    settings.LLM_SHADOW_MODELS = lib.concatStringsSep " " [
      "qwen/qwen3.7-flash@low"
      "tencent/hy4-flash@low"
      "mistralai/mistral-small-3.2-24b-instruct@none"
      "meta/muse-spark-1.3-contributor@low"
    ];
  };

  # The module restarts forever (startLimitIntervalSec = 0), so the unit is
  # never "failed" and alert@ (monitoring.nix) never fires. He doesn't see
  # the log, and a bot that is down can't tell him so: a crash loop must
  # reach me. Network outages (5–10 minutes here) don't count against this:
  # Telethon retries a lost connection forever inside the process, and a
  # poll that fails is retried by the bot, which tells him itself. So 5
  # starts in 30 minutes means it crashes over and over (with RestartSec=30
  # a crash at startup trips it in ~2.5 minutes); it then stays down until
  # `doas systemctl restart casting-filter`. Manual starts and deploys count
  # too, so 5 restarts within 30 minutes by hand also trip it.
  systemd.services.casting-filter = {
    serviceConfig.EnvironmentFile = lib.mkForce [
      config.age.secrets.casting-filter-env.path
      config.age.secrets.casting-filter-owner.path
    ];
    startLimitIntervalSec = lib.mkForce 1800;
    startLimitBurst = 5;
  };
}
