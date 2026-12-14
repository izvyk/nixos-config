{ config, inputs, lib, ... }:
# Casting filter for a friend (an actor): a reader account reads the chats
# on the bot's own list and the castings that may fit him come from his bot.
# Service, hardening and egress allowlist (Telegram, Haimaker, Anthropic) live in
# the module: github:izvyk/telegram-acting-filter-bot. His profile is his own:
# he writes it with /profile in the bot.
#
# Setup is in the bot's README. Here the secrets live in
# secrets/casting-filter-env.age: TG_API_ID, TG_API_HASH, BOT_TOKEN,
# LLM_API_KEY (Haimaker), ANTHROPIC_API_KEY, OWNER_ID, and for the
# application bot APPLY_BOT_TOKEN and APPLY_LLM_API_KEY (Haimaker, for its
# fallback). Only tortila's host key decrypts it: to change it, decrypt
# there (doas age -d -i /etc/ssh/ssh_host_ed25519_key) and encrypt again
# to the key in secrets.nix. Logs:
#   journalctl -u casting-filter -f
{
  imports = [ inputs.casting-filter.nixosModules.default ];

  age.secrets.casting-filter-env.file = ../../secrets/casting-filter-env.age;

  services.casting-filter = {
    enable = true;
    environmentFile = config.age.secrets.casting-filter-env.path;
    # The module's default is max: too dear for ~170 chats and two profiles,
    # and it makes a poll take minutes.
    settings.LLM_REASONING_EFFORT = "medium";
    # Muse through Haimaker (LLM_API_KEY). Haiku on medium had it for a day
    # (13.12.2026) and did worse against Opus, see below. Tried before, in
    # December 2026: Muse on low, Hunyuan hy4-flash, Qwen 3.7 Flash and
    # Mistral Small 3.2 saved $1-3 a month and missed or added more than
    # Muse on medium. The shadows judge every post too, only into the log,
    # to compare (journalctl -u casting-filter | grep shadow).
    settings.LLM_MODEL = "meta/muse-spark-1.3-contributor";
    # The application bot stays on Claude Haiku (ANTHROPIC_API_KEY): its
    # prompt was tuned on it.
    settings.APPLY_LLM_MODEL = "claude-haiku-5-5";
    # Opus on medium as the judge (from 13.12.2026, ~$6/day of the Anthropic
    # credits, Haiku on high a little more). Its first day: Muse on medium
    # agreed with it on 387 posts of 400, Haiku on medium on 367 (extra
    # maybes against a strict profile, a few misses). From 14.12 (~13:30,
    # with the pay rule in the prompt the cascade will use), a day of
    # Haiku and Muse on high and Sonnet on medium (~$3/day) against it, to
    # choose the models for a cascade: cheap ones on every post, a stronger
    # one deciding where they see a fit. Take Opus out after that.
    settings.LLM_SHADOW_MODELS = "claude-opus-5-5 claude-sonnet-5-5 claude-haiku-5-5@high meta/muse-spark-1.3-contributor@high";
    # Asked when Muse is out of order: Haimaker's balance spent or the
    # gateway down (for an hour or ten minutes at a time, see the bot's
    # README). Silent; the bot's /status and the log say so.
    settings.LLM_FALLBACK_MODEL = "claude-haiku-5-5";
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
    startLimitIntervalSec = lib.mkForce 1800;
    startLimitBurst = 5;
  };
}
