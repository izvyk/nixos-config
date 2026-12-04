{
  config,
  lib,
  pkgs,
  ...
}:
# Disk health with alerts to Telegram: SMART (smartd), a monthly btrfs scrub
# and btrfs's per-device error counters. Any of them failing sends a message
# from a bot to the owner's chat.
#
# Secret: secrets/tortila-alerts-env.age, two lines:
#   TELEGRAM_BOT_TOKEN=…   (@BotFather)
#   TELEGRAM_CHAT_ID=…     (numeric; the bot must have been started)
#
# Test the path:  doas tortila-alert "test"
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

  scrubbed = [
    "/"
    "/backup"
  ];
in
{
  age.secrets.tortila-alerts-env.file = ../../secrets/tortila-alerts-env.age;

  environment.systemPackages = [ alert ];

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

  # Reads all data and checks it against the checksums. Exits 3 (unit
  # failed) on errors it could not correct; corrected ones show up in the
  # error counters below. Runs at idle I/O priority. /backup is mounted for
  # it by the automount.
  services.btrfs.autoScrub = {
    enable = true;
    interval = "monthly";
    fileSystems = scrubbed;
  };

  systemd.services = lib.mkMerge [
    {
      # The scrubs run as instances of this template (btrfs-scrub@-.service,
      # btrfs-scrub@backup.service), and each inherits OnFailure; %n is the
      # instance.
      "btrfs-scrub@".onFailure = [ "alert@%n.service" ];

      # Started by OnFailure= of the units here; %i is the failed unit.
      "alert@" = {
        description = "Telegram alert: %i failed";
        after = [ "network-online.target" ];
        wants = [ "network-online.target" ];
        serviceConfig.Type = "oneshot";
        scriptArgs = "%i";
        script = ''
          ${lib.getExe alert} "$1 failed:
          $(${config.systemd.package}/bin/journalctl -u "$1" -n 20 -o cat --no-pager)"
        '';
      };

      smartd.onFailure = [ "alert@%n.service" ];

      # Daily on /. --check exits non-zero if any counter is non-zero.
      btrfs-stats-root = {
        description = "btrfs error counters on /";
        startAt = "daily";
        onFailure = [ "alert@%n.service" ];
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${pkgs.btrfs-progs}/bin/btrfs device stats --check /";
        };
      };
      # /backup on every mount instead of a timer, which would spin the HDD
      # up each day just for this.
      btrfs-stats-backup = {
        description = "btrfs error counters on /backup";
        after = [ "backup.mount" ];
        wantedBy = [ "backup.mount" ];
        onFailure = [ "alert@%n.service" ];
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${pkgs.btrfs-progs}/bin/btrfs device stats --check /backup";
        };
      };
    }
  ];
}
