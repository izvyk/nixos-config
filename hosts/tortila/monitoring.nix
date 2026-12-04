{
  config,
  lib,
  pkgs,
  ...
}:
# Alerts to Telegram: any failed system service or mount, plus disk health
# (SMART via smartd, a monthly btrfs scrub, btrfs's per-device error
# counters). Messages come from a bot in the owner's chat.
#
# Secret: secrets/tortila-alerts-env.age, two lines:
#   TELEGRAM_BOT_TOKEN=…   (@BotFather)
#   TELEGRAM_CHAT_ID=…     (numeric; the bot must have been started)
#
# Test the path:  doas tortila-alert "test"
#           or:   doas systemd-run --unit=alert-test false
#
# The error counters persist on disk, so once one is non-zero the check
# fails (and alerts) every day until it is reset, after dealing with the
# cause:  doas btrfs device stats -z /   (or /backup)
let
  secret = config.age.secrets.tortila-alerts-env.path;

  # Message as arguments. The token goes to curl on stdin (-K -), so it never
  # shows up in a process list.
  alert = pkgs.writeShellApplication {
    name = "tortila-alert";
    runtimeInputs = with pkgs; [
      curl
      gnused
      coreutils
      iconv
    ];
    text = ''
      get() { sed -n "s/^$1=[\"']\{0,1\}\([^\"']*\)[\"']\{0,1\}\$/\1/p" ${secret}; }
      token=$(get TELEGRAM_BOT_TOKEN)
      chat=$(get TELEGRAM_CHAT_ID)
      # Telegram allows 4096 characters. head -c counts bytes and may cut a
      # character in half, which Telegram rejects. iconv -c drops the broken
      # tail but then exits 1, hence the || true.
      text=$(printf "[${config.networking.hostName}] %s" "$*" | head -c 4000 | iconv -c -f utf-8 -t utf-8 2>/dev/null || true)
      printf 'url = "https://api.telegram.org/bot%s/sendMessage"\n' "$token" |
        curl -sS -o /dev/null --fail -m 20 \
          --retry 6 --retry-all-errors --retry-delay 20 \
          -K - --data-urlencode "chat_id=$chat" --data-urlencode "text=$text"
    '';
  };

  # smartd runs this with SMARTD_* set (man 5 smartd.conf, -M exec).
  smartdAlert = pkgs.writeShellScript "smartd-alert" ''
    exec ${lib.getExe alert} "SMART: $SMARTD_DEVICESTRING
    $SMARTD_FULLMESSAGE"
  '';

  # Top-level drop-ins (man systemd.unit, "Example 3"): service.d/ and
  # mount.d/ apply to every service and mount unit, so anything that ends up
  # failed alerts, including units added later and systemd-run ones. The
  # empty file of the same name in alert@.service.d/ takes precedence there,
  # so a failing alert doesn't alert about itself.
  # Units with Restart= only count as failed once their restart limit is
  # hit, so a crash that recovers by itself stays quiet.
  alertOnFailure = pkgs.runCommand "alert-on-failure" { } ''
    d=$out/lib/systemd/system
    for type in service mount; do
      mkdir -p $d/$type.d
      printf '[Unit]\nOnFailure=alert@%%n.service\n' > $d/$type.d/10-alert.conf
    done
    mkdir -p $d/alert@.service.d
    touch $d/alert@.service.d/10-alert.conf
  '';
in
{
  age.secrets.tortila-alerts-env.file = ../../secrets/tortila-alerts-env.age;

  environment.systemPackages = [ alert ];

  systemd.packages = [ alertOnFailure ];

  # %i is the failed unit. At most one message per unit per 6 hours: a timer
  # that fails every 15 minutes (anki-sync) would otherwise flood the chat.
  # The stamp is only set once the message went out.
  systemd.services."alert@" = {
    description = "Telegram alert: %i failed";
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    serviceConfig = {
      Type = "oneshot";
      StateDirectory = "alert";
    };
    scriptArgs = "%i";
    script = ''
      stamp=/var/lib/alert/$1
      if [ -n "$(find "$stamp" -mmin -360 2>/dev/null)" ]; then
        echo "$1: already alerted within the last 6 hours, skipping"
        exit 0
      fi
      ${lib.getExe alert} "$1 failed:
      $(${config.systemd.package}/bin/journalctl -u "$1" -n 20 -o cat --no-pager)"
      touch "$stamp"
    '';
  };

  ### SMART

  services.smartd = {
    enable = true;
    # Messages go through smartdAlert instead.
    notifications.wall.enable = false;
    # -a: health, attributes, error and self-test logs.
    # -n standby,q: skip a check while the backup HDD is spun down (it only
    #   spins while /backup is mounted), so smartd never wakes it.
    # -s: short self-test Sundays 03:00, long one on the 1st at 04:00. On the
    #   HDD these only run if it happens to be spinning then.
    # -M diminishing: repeat an alert after 1, 2, 4, … days while it lasts.
    defaults.autodetected = "-a -n standby,q -s (S/../../7/03|L/../01/./04) -m <nomailer> -M exec ${smartdAlert} -M diminishing";
  };

  ### btrfs

  # Reads all data and checks it against the checksums. The units
  # (btrfs-scrub@-.service, btrfs-scrub@backup.service) exit 3, i.e. fail
  # and alert, on errors that could not be corrected; corrected ones show up
  # in the error counters below. Idle I/O priority. /backup is mounted for it
  # by the automount.
  services.btrfs.autoScrub = {
    enable = true;
    interval = "monthly";
    fileSystems = [
      "/"
      "/backup"
    ];
  };

  # Daily on /. --check exits non-zero if any counter is non-zero.
  systemd.services.btrfs-stats-root = {
    description = "btrfs error counters on /";
    startAt = "daily";
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${pkgs.btrfs-progs}/bin/btrfs device stats --check /";
    };
  };
  # /backup on every mount instead of a timer, which would spin the HDD up
  # each day just for this.
  systemd.services.btrfs-stats-backup = {
    description = "btrfs error counters on /backup";
    after = [ "backup.mount" ];
    wantedBy = [ "backup.mount" ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${pkgs.btrfs-progs}/bin/btrfs device stats --check /backup";
    };
  };
}
