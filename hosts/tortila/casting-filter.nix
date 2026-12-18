{ config, inputs, lib, pkgs, ... }:
# Casting filter for a friend (an actor): a reader account reads the chats
# on the bot's own list and the castings that may fit him come from his bot.
# Service, hardening and egress allowlist (Telegram, Haimaker, Anthropic) live in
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
    # Muse through Haimaker (LLM_API_KEY). Haiku on medium had it for a day
    # (13.12.2026) and did worse against Opus, see below. Tried before, in
    # December 2026: Muse on low, Hunyuan hy4-flash, Qwen 3.7 Flash and
    # Mistral Small 3.2 saved $1-3 a month and missed or added more than
    # Muse on medium.
    # From 17.12.2026 the contributor models are gone from Haimaker (400
    # "not found"), and the bot took that for a bad request, not an
    # outage: nothing was filtered from 16:08. Sonnet filtered meanwhile.
    # From 18.12.2026 Muse ember 1.1 ($0.07/$0.35 per 1M, ~$0.3/day): in the
    # shadow it agreed with Sonnet on 91-93%, and where they differed it was
    # mostly ember that was right (a 50-minute show isn't a full shift).
    settings.LLM_MODEL = "meta/muse-ember-1.1";
    # The application bot on Claude Sonnet (ANTHROPIC_API_KEY, high effort):
    # a reply must be exact, and there are only a couple a day (~$0.05
    # each). Its prompt was tuned on Haiku, its fallback is Muse (its own
    # APPLY_LLM_API_KEY), since Sonnet is the filter's fallback too.
    settings.APPLY_LLM_MODEL = "claude-sonnet-5-5";
    # 13.-15.12.2026 Opus on medium judged every post (~$7/day). Against it over a day (578
    # posts x profiles): Muse on medium agreed on 93%, Muse on high 94%,
    # Sonnet on medium 90% (stricter: misses), Haiku on high 85% (extra
    # maybes, and it read "busy" dates in a profile as free). A cascade
    # (Muse, then Opus where Muse sees a fit) would cost ~$1.3/day for
    # 98%, but only drops extra posts, never brings back a miss: not
    # worth it. Muse on high as a shadow also doubled Haimaker's spend.
    # Muse on max in the shadow on 16.12.2026 (562 posts x profiles):
    # agreed with medium on 95%, and of the 30 differences neither was
    # right more often (max missed rules from a profile as often as it
    # fixed medium's slips). Median 12 s against 9 s, 60% more output
    # tokens. Medium stays.
    # From 16.12.2026 ~18:10 Haimaker answers 404 for both Muse
    # contributor models (1.3 and 1.2; the paid ones and ember work):
    # Sonnet filters meanwhile (~$3/day), and the bot goes back to Muse by
    # itself once it answers. Muse ember 1.1 ($0.07/$0.35 per 1M, ~$0.3/day)
    # in the shadow for a day against Sonnet: a cheap stand-in if close.
    # Ember 16.-17.12.2026 against Sonnet (407 posts x profiles): 93% the
    # same; it drops posts with no role or pay that Sonnet calls maybe.
    # From 17.12.2026 Gemini Decision 2 (OpenRouter, $0.10 per 1M input,
    # output free; DECISION_API_KEY) in the shadow too, to become the main
    # model if close to Sonnet. Its odds are logged, to tune DECISION_NO.
    # Overnight (134 posts x profiles) it agreed with Sonnet on 87%, but let
    # through junk (couriers, paid actor bases, roles past the profile's age
    # and dates); no threshold fixed that. Where it said "no" at >= 0.9
    # (77%), Sonnet never showed the post: maybe a cheap first sieve.
    settings.LLM_SHADOW_MODELS = "google/gemini-decision-2";
    # Asked when Muse is out of order: Haimaker's balance spent or the
    # gateway down (for an hour or ten minutes at a time, see the bot's
    # README). Silent for him; the bot's /status and the log say so, and
    # casting-filter-llm-check below tells me. Sonnet, not Haiku: Haiku
    # filtered alone for 10 hours on 15.12.2026 and read his "busy"
    # dates as free; Sonnet got them right. ~$3/day of the Anthropic
    # credits while it stands in.
    settings.LLM_FALLBACK_MODEL = "claude-sonnet-5-5";
  };

  # A model out of order for over half an hour (Muse: Haimaker's budget
  # spent, the gateway or the model down; Sonnet: Anthropic's credits):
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
      failed=$(printf '%s\n' "$recent" | grep -cE ' failed \(|ERROR casting_filter: channel ' || true)
      judged=$(printf '%s\n' "$recent" | grep -v ' shadow ' | grep -cE ' for [0-9]+: (yes|no|maybe) ' || true)
      if [ "$failed" -ge 10 ] && [ "$judged" -eq 0 ]; then
        echo "No verdicts for 30 min, $failed failures, the last:"
        printf '%s\n' "$recent" | grep -E ' failed \(|ERROR casting_filter: channel ' | tail -1 | cut -c1-500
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
