{
  config,
  lib,
  pkgs,
  username,
  inputs,
  ...
}:

let
  # 1. We create a custom Tesseract instance with exactly the languages you need.
  # This avoids global bloat and ensures the data is present for this script.
  tesseract-ocr = pkgs.tesseract.override {
    enableLanguages = [
      "rus"
      "eng"
      "deu"
    ];
  };

in
{
  imports = [
    inputs.home-manager.nixosModules.home-manager
  ];

  # System-wide, not per-user: Quick Unlock authenticates through polkit,
  # which reads action files only from the system profile.
  environment.systemPackages = [ pkgs.keepassxc ];

  # 2. Tell Home Manager to use the global system packages
  home-manager.useGlobalPkgs = true;
  home-manager.useUserPackages = true;

  # The activation at boot (0.8 s) held back the login screen, which only
  # needs it done before the user logs in. Logins start the user's systemd
  # instance, so it waits there instead.
  systemd.services."home-manager-${username}".before = lib.mkForce [
    "user@${toString config.users.users.${username}.uid}.service"
  ];

  home-manager.users.${username} =
    { pkgs, ... }:
    {
      # home.stateVersion = "25.11";

      home.pointerCursor = {
        enable = true;
        name = "Bibata-Modern-Classic";
        package = pkgs.bibata-cursors;
        size = 24;
        gtk.enable = true;
        x11.enable = true; # Keep this true even on Wayland; many XWayland apps (like Electron) need it
      };

      # GTK3/GTK4 cursor config for XWayland apps
      gtk = {
        enable = true;
        cursorTheme = {
          name = "Bibata-Modern-Classic";
          package = pkgs.bibata-cursors;
          size = 24;
        };
      };

      # 1. Your user-specific packages go here!
      home.packages = with pkgs; [
        # firefox
        # The terminal, since 2026-12-12 (measured against Ghostty and foot:
        # chezmoi TODO.md); config in chezmoi.
        unstable.kitty
        # unstable.warp-terminal
        # unstable.nushell
        # yandex-music
        # kdePackages.filelight
        # Temporary until brave-origin is fixed
        brave-origin
        baobab
        # materialgram
        # telegram-desktop
        mpv
        # vscode
        qpwgraph
        cameractrls-gtk4
        eza
        # fusuma
        wl-clipboard
        # go
        playerctl
        udiskie
        # quickshell
        # yandex-music
        unstable.zed-editor
        unstable.claude-code
        unstable.claude-agent-acp
        # Agent multiplexer; herdr-mobile on the phone attaches to it over
        # SSH (sshd.nix); needs >= 0.9 for the app's remote-api-bridge.
        herdr
        # The newer stack: herdr-core (`hc`) runs the terminals, the desktop
        # app and the official phone app (dev.herdr.app) attach to it. A
        # separate server from the TUI above: agents started in one don't
        # show in the other. `hc update` can't replace a store path; update
        # through nixpkgs.
        herdr-core
        herdr-desktop
        # Shell history + agent threads, synced to tortila (svc:atuin).
        # Threads need >= 18.24. Config is in chezmoi.
        atuin
        bubblewrap
        # Desktop client for tortila's T3 Code (Connections → Add environment).
        # Unwrapped: the wrapper only adds agent CLIs (codex, gh, git) for a
        # local backend, and agents don't run here.
        unstable.t3code.unwrapped
        # Config, roles and the fish key binding are in chezmoi.
        aichat
        poppler-utils # pdftotext, for `aichat -f file.pdf`
        # unstable.pi-coding-agent
        # unstable.antigravity-ide
        lazygit
        yazi
        # gnumake
        # gcc
        # glibc.static
        # chromium
        # libreoffice
        # zoom-us
        libnotify

        swayimg
        libheif
        libjxl # cjxl/djxl: the photo library is JPEG XL; Nautilus "JXL to JPG"
        parallel
        imagemagickBig
        # unzip
        dotool
        tesseract-ocr
        zbar
        pulseaudio
        ddcutil

        qt6.qtwayland
        kdePackages.qttools
        fd

        chezmoi
        delta
        easyeffects

        unstable.devenv
        gocryptfs
        obsidian
        tuxguitar
        gnome-podcasts
        cassette
      ];

      programs.vicinae = {
        enable = true;
        systemd = {
          enable = true;
          autoStart = true;
          target = "graphical-session.target";
        };
        # vicinae-server writes ~/.mozilla/native-messaging-hosts/
        # com.vicinae.vicinae.json itself at every start. The Home Manager copy
        # (on by default for stateVersion < 26.11) then can't be linked, and
        # the whole activation fails.
        enableFirefoxIntegration = false;
      };

      # kitty with no window from login: Super+Return (gnome.nix) runs kitty
      # --single-instance, which opens its window in this process, ~65 ms
      # instead of ~340 ms for a new one (~150 MB resident). A restart closes
      # every kitty window, so a rebuild leaves it running (keep-old).
      # After a reboot it brings back the saved windows
      # (restore_session_after_logout in kitty.conf). --start-as=hidden would
      # hide those too, so the startup session hides just its own window. It is
      # saved as a normal one, hence it also hides itself when restored.
      # toFile: the path depends only on the text. kitty restores windows only
      # into an instance with the same arguments, and a writeText path would
      # change with nixpkgs.
      systemd.user.services.kitty = {
        Unit = {
          Description = "kitty instance for new terminal windows";
          PartOf = [ "graphical-session.target" ];
          After = [ "graphical-session.target" ];
          X-SwitchMethod = "keep-old";
        };
        Service = {
          # "-": if it fails, kitty still starts, with plain shells.
          ExecStartPre = "-${pkgs.unstable.kitty}/bin/kitty +launch ${./kitty-resume-claude.py}";
          ExecStart = "${pkgs.unstable.kitty}/bin/kitty --single-instance -o startup_session=${builtins.toFile "hidden.kitty-session" ''
            os_window_state hidden
            launch --allow-remote-control --remote-control-password '"" resize-os-window' /bin/sh -c 'kitten @ resize-os-window --self --action=hide; exec sleep infinity'
          ''}";
          Restart = "on-failure";
        };
        Install.WantedBy = [ "graphical-session.target" ];
      };

      # This value determines the Home Manager release that your configuration is
      # compatible with. This helps avoid breakage when a new Home Manager release
      # introduces backwards incompatible changes.
      #
      # You should not change this value, even if you update Home Manager. If you do
      # want to update the value, then make sure to first check the Home Manager
      # release notes.
      home.stateVersion = "25.11"; # Please read the comment before changing.
    };
}
