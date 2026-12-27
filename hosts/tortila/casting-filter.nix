{ config, inputs, lib, pkgs, cloudflare-domain, ... }:
# Casting filter for a friend (an actor): a reader account reads the chats
# on the bot's own list and the castings that may fit him come from his bot.
# Service, hardening and egress allowlist (Telegram, Cloudflare for Haimaker
# and OpenRouter, Anthropic) live in
# the module: github:izvyk/telegram-acting-filter-bot. His profile is his own:
# he writes it with /profile in the bot.
#
# Setup is in the bot's README. Here the secrets live in
# secrets/casting-filter-env.age: TG_API_ID, TG_API_HASH, BOT_TOKEN,
# LLM_API_KEY (Haimaker), ANTHROPIC_API_KEY, DECISION_API_KEY
# (OpenRouter, for Gemini Decision 2), OWNER_ID, ADMIN_IDS (who
# else may change the list of chats: me), and for the application bot
# APPLY_BOT_TOKEN and APPLY_LLM_API_KEY (Haimaker, for its fallback). Only tortila's host key decrypts it: to change it, decrypt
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
    # Gemini Decision 2 ($0.10 per 1M
    # input, output free; ~4K tokens a check, ~$0.2/day; answers in 1-2 s).
    # It writes no text: nine questions per post and person, the verdict is
    # computed from the probabilities (the bot's decision.py). Designed and
    # tested offline on 18.12.2026 on three labeled sets of past posts
    # (~200 checks each, the last one blind): 3-5% errors, no miss for him,
    # fewer than Sonnet or Muse ember. No built-in preferences: what to send
    # is the profile's; both profiles were rewritten to say it (date lines
    # with their conditions, kinds of work).
    # History: Muse spark 1.3 contributor (Haimaker) until it vanished on
    # 16.-17.12.2026; Opus as a judge 13.-15.12 (Muse 93%, Sonnet 90%,
    # Haiku 85%: it read "busy" dates as free); Muse ember 1.1 and Sonnet
    # filtered 17.-18.12.
    settings.LLM_MODEL = "google/gemini-decision-2";
    # Since 19.12.2026 through Haimaker (the same model and answers as on
    # OpenRouter, without its fee and VAT), with the gateway's key. Haimaker's
    # budget counter overcounted decision calls on 18.12 (~$0.02 a call
    # against ~$0.0004 billed): the key's budget is $10 to be safe.
    settings.DECISION_BASE_URL = "https://api.haimaker.ai/v1";
    settings.DECISION_PATH = "/systemone";
    # A short check of each post for everyone before the full ones (the bot's
    # gate.py): is anyone sought, which sex, what age. In a week of December
    # 2026 those made 62% of 3833 full checks a "no". "log" skips nothing: it
    # logs what it would skip and where the full check disagrees (DIFFERS),
    # at the price of one short request a post. "on", if that log is good.
    settings.GATE = "log";
    # The application bot on Claude Sonnet (ANTHROPIC_API_KEY, high effort):
    # a reply must be exact, and there are only a couple a day (~$0.05
    # each). Its fallback is ember (its own APPLY_LLM_API_KEY).
    settings.APPLY_LLM_MODEL = "claude-sonnet-5-5";
    # When Decision 2 is out of order (OpenRouter's balance, an outage):
    # Muse ember (Haimaker, ~$0.3/day while it stands in), and if Haimaker
    # is down too, Sonnet (~$3/day of the Anthropic credits). The first one
    # also writes what a decision model can't: the repeat check. Silent for
    # him; /status and the log say so, casting-filter-llm-check tells me.
    settings.LLM_FALLBACK_MODEL = "meta/muse-ember-1.1 claude-sonnet-5-5";
    # The Mini App with the profile (its page: worker/ in the bot's repo,
    # deployed to Cloudflare by hand, see its README).
    webappUrl = "https://casting.${cloudflare-domain}";
  };

  # Public on purpose (Access application "casting-profile (Telegram Mini
  # App)": bypass, since Access denies hostnames without one): Telegram opens
  # the page for the people the bot has invited. The Worker on this hostname answers
  # everything but /api/profile itself and lets that one through only with
  # Telegram's signature for this bot; the bot checks the signature again
  # and who it is. A unix socket: no port, and the bot's IP filter stays
  # as it is.
  services.cloudflared.tunnels."81f0efdc-2c1f-4e98-a948-a598866e4039".ingress."casting.${cloudflare-domain}" = {
    service = "unix:/run/casting-filter/web.sock";
    path = "^/api/profile$";
  };

  # A model out of order for over half an hour (Decision 2: OpenRouter's
  # balance; ember: Haimaker's budget, the gateway or the model down;
  # Sonnet: Anthropic's credits):
  # its fallback answers for it, silently. This check fails then, so
  # alert@ (monitoring.nix) tells me, at most every 6 hours while it
  # lasts. From the bot's log, per model: see the comment in the script.
  # A restart of the bot ends an episode (a deploy during an outage delays
  # the alert by half an hour).
  systemd.services.casting-filter-llm-check = {
    description = "Casting filter's models answer";
    startAt = "*:0/15";
    path = [ pkgs.gawk pkgs.gnugrep pkgs.coreutils ];
    serviceConfig = {
      Type = "oneshot";
      DynamicUser = true;
      SupplementaryGroups = [ "systemd-journal" ];
    };
    script = ''
      bad=0
      # Any failure the bot doesn't take for an outage (17.12.2026: Haimaker
      # answered 400 for a model it dropped, and nothing was filtered for
      # hours): posts fail and none is judged for half an hour.
      recent=$(journalctl -u casting-filter --since -30min -o cat -q --no-pager)
      # The bot's own failures only: Telethon's "Connect call failed (...)"
      # while the internet is down (19.12.2026 05:00) is no post failing.
      failed=$(printf '%s\n' "$recent" | grep -cE 'casting_filter: post .* failed \(|ERROR casting_filter: channel ' || true)
      judged=$(printf '%s\n' "$recent" | grep -v ' shadow ' | grep -cE ' for [0-9]+: (yes|no|maybe) ' || true)
      if [ "$failed" -ge 10 ] && [ "$judged" -eq 0 ]; then
        echo "No verdicts for 30 min, $failed failures, the last:"
        printf '%s\n' "$recent" | grep -E 'casting_filter: post .* failed \(|ERROR casting_filter: channel ' | tail -1 | cut -c1-500
        bad=1
      fi
      journalctl -u casting-filter --since -2d -o short-unix -q --no-pager \
        --grep 'out of order|answers again|Started Casting filter bot' |
      awk -v now="$(date +%s)" '
        # Per model: an episode is from its first "out of order" line to "answers
        # again" or a restart. A hold that runs out with nothing asked (no posts)
        # logs nothing, so the episode is open until its last hold ran out (+5
        # min), and a line within two holds and half an hour after the last one
        # carries on the same episode. It alerts once open for half an hour, and
        # keeps failing (alert@ repeats every 6 hours only) through quiet gaps of
        # an episode that was long already.
        /Started Casting filter bot/ { delete begun; next }
        { m = ""; for (i = 1; i <= NF; i++) if ($i == "casting_filter.llm:") { m = $(i + 1); break } }
        m == "" { next }
        / answers again$/ { delete begun[m]; next }
        / out of order / {
          hold = 60 * (match($0, / answers for ([0-9]+) min/, h) ? h[1] : 60)
          if (!(m in begun) || $1 > keep[m]) { begun[m] = $1; why[m] = $0 }
          open[m] = $1 + hold + 300
          keep[m] = $1 + 2 * hold + 1800
        }
        END {
          bad = 0
          for (m in begun) {
            long = open[m] - begun[m] > 1800
            if (now - begun[m] > 1800 && (now <= open[m] || (long && now <= keep[m]))) {
              first = why[m]; sub(/^.*casting_filter\.llm: /, "", first)
              printf "Out of order for %d min, since: %s\n", (now - begun[m]) / 60, first
              bad = 1
            }
          }
          exit bad
        }
      ' || bad=1
      exit $bad
    '';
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
