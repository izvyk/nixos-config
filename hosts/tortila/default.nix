# Edit this configuration file to define what should be installed on
# your system. Help is available in the configuration.nix(5) man page, on
# https://search.nixos.org/options and in the NixOS manual (`nixos-help`).

{
  config,
  pkgs,
  inputs,
  ...
}:
let
  # Define public keys once for strict reuse across OS access
  mySshKeys = [
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHXxFYMJ2igPzcf0Zc3w1X/C7EJ/ql8F8wu2Z/V2RwZ7 philipp@mukosey.com" # laptop
  ];
  backupreaderSshKeys = [
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJlSi2Gk+jQfi5oOO+/FLXPQIe2Iv65cLuQO9v1zsWoK philipp@mukosey.com"
  ];
in
{
  imports = [
    ./hardware-configuration.nix
    ./datasync.nix
    ./network.nix
    ../../modules/neovim.nix
    ../../modules/upd.nix
    ../../modules/secure-boot.nix
    ./services.nix
    ./anki.nix
    ./sandbox-net.nix
    ./t3code.nix
    ./herdr.nix
    ./hermes.nix
    ./minilab.nix
    ./casting-filter.nix
    ./monitoring.nix
    ./auto-deploy.nix
    ../../modules/nixpkgs-overlay.nix

    inputs.agenix.nixosModules.default
  ];

  nixpkgs.config.allowUnfree = true;

  # The roots of the agent boxes and NixOS containers. With idmap their files
  # sit on disk with the box's own UIDs, so a setuid file box root makes is a
  # setuid-root file for anyone on the host who can reach it. Root only.
  systemd.tmpfiles.rules = [ "d /var/lib/nixos-containers 0700 root root -" ];

  nix = {
    gc = {
      automatic = true;
      dates = "weekly";
      options = "--delete-older-than 30d";
    };
    # Below the services in priority, but not starved: with "idle", builds
    # only ran while nothing else (immich, the VM) wanted CPU or disk.
    daemonCPUSchedPolicy = "batch";
    daemonIOSchedClass = "best-effort";
    daemonIOSchedPriority = 7;
    settings = {
      auto-optimise-store = true;
      # i5-9400T: 6 cores, no SMT. Most derivations in an update are tiny and
      # take ~2 s each mostly for setup and little CPU, so run four at a time
      # (4 x 2 = 8 threads on 6 cores is fine for those).
      cores = 2;
      max-jobs = 4;

      experimental-features = [
        "nix-command"
        "flakes"
      ];
    };
  };

  ### GENERAL

  services.earlyoom.enable = true;

  time.timeZone = "Europe/Berlin";
  i18n.defaultLocale = "en_US.UTF-8";

  ### BOOT

  # Hardware watchdog: when PID 1 stops pinging it for 120 s (hung kernel or
  # systemd), the board resets. Armed in the initrd too, so a boot that hangs
  # there resets as well, and boot counting falls back after three. iTCO_wdt
  # is /dev/watchdog0 here (the board also has intel_oc_wdt); on this PCH
  # i2c_i801 creates the iTCO device. Waiting at the LUKS prompt doesn't
  # trigger it: systemd keeps pinging meanwhile.
  # The module loads after PID 1 starts, and systemd retries opening the
  # device only every 30-60 s, so a normal 6 s initrd never arms it (one
  # "Using hardware watchdog" line, after the switch root); an initrd that
  # hangs does get it within a minute.
  systemd.settings.Manager.RuntimeWatchdogSec = "120s";
  boot.initrd.systemd.settings.Manager.RuntimeWatchdogSec = "120s";
  boot.initrd.kernelModules = [
    "i2c_i801"
    "iTCO_wdt"
  ];
  # A failing mount in the main system (/ is the initrd's, see
  # boot.panic_on_fail) would otherwise stop the boot in emergency mode,
  # without SSH or Tailscale. Now the boot goes on and the failed mount
  # alerts (monitoring.nix).
  systemd.enableEmergencyMode = false;

  boot = {
    resumeDevice = "/dev/mapper/cryptroot";
    # LTS: a new major version once a year, not every two months, and with
    # fewer regressions; auto-deploy.nix reboots into new kernels unattended.
    kernelPackages = pkgs.linuxPackages;
    consoleLogLevel = 0;
    loader = {
      timeout = 0;
      # lanzaboote (modules/secure-boot.nix) installs systemd-boot and takes these
      # settings.
      systemd-boot.consoleMode = "keep";
      systemd-boot.configurationLimit = 10;
      # No editing the kernel command line at the boot menu: `init=/bin/sh`
      # there is a root shell as soon as the disk is unlocked.
      systemd-boot.editor = false;
      efi.canTouchEfiVariables = true;
    };
    # Automatic boot assessment (systemd.io/AUTOMATIC_BOOT_ASSESSMENT): a new
    # generation gets three tries. systemd-boot counts one down per boot, and
    # systemd-bless-boot marks it good once boot-complete.target is reached.
    # At zero it counts as bad and systemd-boot boots the previous one. Needs
    # something that reboots a failed boot: panic=10 and boot.panic_on_fail
    # below, and the hardware watchdog (RuntimeWatchdogSec above, initrd
    # included). auto-deploy.nix alerts on a fallback.
    # boot-complete.target only waits for sysinit.target, so this covers the
    # kernel, the initrd and early boot; a generation with broken networking
    # still counts as good.
    lanzaboote.bootCounting.initialTries = 3;
    # cryptroot unlocks from the TPM, sealed to PCR 7 (Secure Boot state and
    # our enrolled keys), so the server comes back up unattended after power
    # loss or a kernel update. Only kernels signed with our keys get the key;
    # a tampered /boot or Secure Boot switched off falls back to the LUKS
    # passphrase, typed at the console (no SSH unlock in the initrd).
    # tpm2-device=auto is required: without it systemd-cryptsetup silently
    # skips the TPM token in the header and goes straight to the prompt.
    #
    # Also sealed to PCR 15 at its initial value (all zeros): every volume
    # unlocked in the initrd extends PCR 15 with its volume key
    # (tpm2-measure-pcr). Without that, an attacker could attach a fake LUKS
    # volume with cryptroot's UUID, unlock it with their own passphrase, boot
    # their own (signed-chain-intact) userspace and unseal our key, since
    # PCR 7 still matches. With it, unlocking their volume first changes
    # PCR 15 and the TPM refuses.
    #
    # One-time, after Secure Boot is enabled, as root:
    #   systemd-cryptenroll --wipe-slot=tpm2 --tpm2-device=auto \
    #     --tpm2-pcrs=7+15:sha256=0000000000000000000000000000000000000000000000000000000000000000 \
    #     /dev/disk/by-uuid/854c58ed-ff29-4017-806d-132916519a5d
    # Re-enroll the same way after changing Secure Boot keys or a firmware
    # update that changes PCR 7, then redo the LUKS header backup.
    initrd.luks.devices."cryptroot".crypttabExtraOpts = [
      "tpm2-device=auto"
      "tpm2-measure-pcr=yes"
    ];
    kernel.sysctl = {
      "vm.swappiness" = 40;
    };
    kernelParams = [
      "resume_offset=533760"
      # Reboot 10 s after a kernel panic instead of hanging (boot counting).
      "panic=10"
      # A failed initrd (root device not found, a failing mount) ends in
      # emergency.target, which waits at the console forever (no emergency
      # shell there) while PID 1 keeps the watchdog happy. This makes it
      # panic instead, so boot counting gets its reboot. A TPM refusal is
      # different: the passphrase prompt waits, as it should.
      "boot.panic_on_fail"
      "zswap.enabled=1"
      "zswap.compressor=zstd"
      "zswap.max_pool_percent=30"
    ];
  };

  ### USERS

  users.mutableUsers = false;

  age.secrets.user-dev-password = {
    file = ../../secrets/user-dev-password.age;
    mode = "0400";
    owner = "root";
  };

  # Passwords come from agenix (mutableUsers = false), not passwd.
  users.users = {
    dev = {
      isNormalUser = true;
      uid = 1001;
      shell = pkgs.fish;
      description = "Primary Administrative User";
      extraGroups = [ "wheel" ];
      openssh.authorizedKeys.keys = mySshKeys;
      hashedPasswordFile = config.age.secrets.user-dev-password.path;
      packages = [ ];
    };
    backupreader = {
      isNormalUser = true;
      uid = 1000;
      description = "Backup reader user";
      extraGroups = [ ];
      openssh.authorizedKeys.keys = backupreaderSshKeys;
      hashedPasswordFile = null;
      hashedPassword = null;
      createHome = false;
      useDefaultShell = false;
      shell = "${pkgs.util-linux}/bin/nologin";
      packages = [ ];
    };
  };

  programs.fish.enable = true;

  # No /share/doc of the packages (man pages stay): nobody reads it here, and
  # it must be built. On 1.1.2027 Python 3.14.11's didn't build in the
  # channel, and that failed every deploy. The containers: agent-box.nix.
  documentation.doc.enable = false;

  environment.systemPackages = with pkgs; [
    btop
    agenix
    git
    cryptsetup
    bat
    zoxide
    tmux
  ];

  ### SECURITY

  security.sudo.enable = false;
  security.doas = {
    enable = true;
    extraRules = [
      {
        groups = [ "wheel" ];
        persist = true;
        # Explicitly whitelist ONLY what is safe and necessary
        setEnv = [
          "-SSH_AUTH_SOCK" # doas.nix module adds this by default. We don't want user's SSH agent to leak into root's environment
          "COLORTERM"
          "TERM"
        ];
      }
    ];
  };

  # This option defines the first version of NixOS you have installed on this particular machine,
  # and is used to maintain compatibility with application data (e.g. databases) created on older NixOS versions.
  #
  # Most users should NEVER change this value after the initial install, for any reason,
  # even if you've upgraded your system to a new NixOS release.
  #
  # This value does NOT affect the Nixpkgs version your packages and OS are pulled from,
  # so changing it will NOT upgrade your system - see https://nixos.org/manual/nixos/stable/#sec-upgrading for how
  # to actually do that.
  #
  # This value being lower than the current NixOS release does NOT mean your system is
  # out of date, out of support, or vulnerable.
  #
  # Do NOT change this value unless you have manually inspected all the changes it would make to your configuration,
  # and migrated your data accordingly.
  #
  # For more information, see `man configuration.nix` or https://nixos.org/manual/nixos/stable/options#opt-system.stateVersion .
  system.stateVersion = "25.11"; # Did you read the comment?
}
