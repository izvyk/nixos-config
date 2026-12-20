{
  config,
  pkgs,
  lib,
  ...
}:
let
  laptop-btrbk-ssh = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEYWZRLwcu6Q/TkiMYKxyNpQI8sUJnnv5pgo6ewfBpLT btrbk@NixPC";
  disk = "/dev/disk/by-id/ata-ST1000LM035-1RK172_ZDE7MS86";
in
{
  age.secrets.backup-luks = {
    file = ../../secrets/backup-luks.age;
    owner = "root";
    mode = "0400";
  };

  environment.etc.crypttab.text = ''
    cryptbackup UUID=35f3946f-aae9-4f3e-b652-ff3bce457d2f ${config.age.secrets.backup-luks.path} luks,nofail,noauto,timeout=10
  '';

  fileSystems."/backup" = {
    device = "/dev/mapper/cryptbackup";
    fsType = "btrfs";
    options = [
      "subvol=/"
      "compress=zstd:3"
      "noatime"
      "nossd"
      "nofail"
      "noauto"
      "x-systemd.automount"
      "x-systemd.idle-timeout=15min"
      "x-systemd.device-timeout=30s"
      "x-systemd.requires=systemd-cryptsetup@cryptbackup.service"
    ];
  };

  systemd.services.backup-hdd-power = {
    description = "APM while backup is mounted, standby when it's not";
    before = [ "backup.mount" ];
    partOf = [ "backup.mount" ];
    wantedBy = [ "backup.mount" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${pkgs.hdparm}/bin/hdparm -B 254 -S 0 ${disk}";
      ExecStop = "${pkgs.hdparm}/bin/hdparm -y ${disk}";
    };
  };

  # Local snapshots for undoing mistakes (a bad migration after a deploy, a
  # deleted file). Same disk, so no backup. Hourly, kept 24 hours, then one
  # per day for a week. @ holds /var/lib. Nested subvolumes are not part of
  # its snapshot: Docker's image subvolumes and the empty machines/portables
  # are skipped on purpose. Keep service state in plain directories, or it
  # is left out.
  # Restore a file: cp -a /.btrfs-fsroot/@snapshots/@.<stamp>/var/lib/... ...
  services.btrbk.instances.snapshots = {
    onCalendar = "hourly";
    settings = {
      snapshot_preserve_min = "latest";
      snapshot_preserve = "24h 7d";
      volume."/.btrfs-fsroot" = {
        snapshot_dir = "@snapshots";
        subvolume = {
          "@" = { };
          "@home" = { };
        };
      };
    };
  };

  # Old snapshots keep files whose permissions were later tightened.
  systemd.tmpfiles.rules = [ "v /.btrfs-fsroot/@snapshots 0700 root root -" ];

  services.btrbk = {
    extraPackages = [ pkgs.mbuffer ];
    sshAccess = [
      {
        key = "${laptop-btrbk-ssh}";
        roles = [
          "info"
          "target"
          "delete"
        ];
      }
    ];
  };
}
