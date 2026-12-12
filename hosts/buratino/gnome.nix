{
  lib,
  pkgs,
  username,
  inputs,
  ...
}:

let
  # GNOME 51 support that upstream has (merged or in a PR) but
  # extensions.gnome.org doesn't ship yet. Drop each once nixpkgs has a
  # release listing 51.
  withShell51 =
    ext:
    ext.overrideAttrs (old: {
      nativeBuildInputs = (old.nativeBuildInputs or [ ]) ++ [ pkgs.jq ];
      postInstall = (old.postInstall or "") + ''
        m=$out/share/gnome-shell/extensions/${ext.extensionUuid}/metadata.json
        jq '."shell-version" += ["51"]' "$m" > "$m.tmp"
        mv "$m.tmp" "$m"
      '';
    });

  # GNOME 50 dropped St.BoxLayout.set_vertical(); kgshank/gse-disconnect-wifi
  # PR #49 moves to `orientation`.
  disconnect-wifi = withShell51 (
    pkgs.gnomeExtensions.disconnect-wifi.overrideAttrs (old: {
      patches = (old.patches or [ ]) ++ [
        (pkgs.fetchpatch {
          url = "https://github.com/kgshank/gse-disconnect-wifi/compare/45637efd3dd42343ed49ae24a55d35bd139c9ba1...d231cf164f75ef39e07108531fbe9fb7236b64c0.diff";
          includes = [ "extension.js" ];
          stripLen = 1;
          hash = "sha256-dCy/U+3HepGmi4nPPaaxNRwTk5nqF2ODCEkjdDzSpW4=";
        })
      ];
    })
  );
  # Custom shortcuts, each in the customN slot of its place in this list. Every
  # slot gets all four fields, so reordering leaves no stale value behind.
  customKeybindings =
    lib.imap0
      (i: k: {
        name = "org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/custom${toString i}";
        value = {
          enable-in-lockscreen = false;
        }
        // k;
      })
      [
        {
          name = "Terminal";
          binding = "<Super>Return";
          command = "ghostty";
        }
        # kitty on test: one process for all windows, ~60 ms per new window.
        {
          name = "Terminal (kitty)";
          binding = "<Shift><Super>Return";
          command = "kitty --single-instance --start-as=maximized";
        }
        {
          name = "Vicinae: toggle";
          binding = "<Super>d";
          command = "vicinae toggle";
        }
        {
          name = "Vicinae clipboard manager";
          binding = "<Super>v";
          command = "vicinae deeplink vicinae://launch/clipboard/history";
        }
        {
          name = "Vicinae emoji picker";
          binding = "<Super>period";
          command = "vicinae deeplink vicinae://launch/core/search-emojis";
        }
        {
          name = "Correct German text in the clipboard";
          binding = "<Super>g";
          command = "/home/${username}/.local/bin/de-fix";
        }
        # GNOME locks the screen (animated) before every sleep and holds the
        # sleep until it's done, so asking for sleep is lock-and-sleep in one.
        {
          name = "Lock and sleep";
          binding = "F21";
          command = "${pkgs.systemd}/bin/systemctl suspend-then-hibernate";
        }
        # The mouse's thumb wheel (F14/F15), and with the right button held, its
        # brightness (F16/F17).
        {
          name = "Volume down";
          binding = "F14";
          command = "/home/${username}/.local/bin/volume down";
        }
        {
          name = "Volume up";
          binding = "F15";
          command = "/home/${username}/.local/bin/volume up";
        }
        {
          name = "Brightness down";
          binding = "F16";
          command = "/home/${username}/.local/bin/brightness down";
        }
        {
          name = "Brightness up";
          binding = "F17";
          command = "/home/${username}/.local/bin/brightness up";
        }
        # A key press is one event, the wheel sends dozens: 4% per press, on the
        # panel and on monitors alike. enable-in-lockscreen: GNOME's own keys
        # work there, so these must too (pointer-monitor stays on while locked).
        {
          name = "Brightness down (keys)";
          binding = "XF86MonBrightnessDown";
          command = "/home/${username}/.local/bin/brightness down 4";
          enable-in-lockscreen = true;
        }
        {
          name = "Brightness up (keys)";
          binding = "XF86MonBrightnessUp";
          command = "/home/${username}/.local/bin/brightness up 4";
          enable-in-lockscreen = true;
        }
        # Stock keyboard for someone else and back: US layout, keyd and logid
        # off (chezmoi; doas rules in input.nix).
        {
          name = "Toggle stock keyboard";
          binding = "<Super>Delete";
          command = "/home/${username}/.local/bin/xkb-default-toggle";
        }
      ];
in
{

  # imports = [
  # ];

  services.displayManager.gdm.enable = true;
  services.desktopManager.gnome.enable = true;

  # gnome-session 50 no longer runs gnome-keyring's autostart entries, and
  # nixpkgs builds gnome-keyring without its systemd units. So the first app
  # asking for secrets D-Bus-starts a second daemon, which re-initialises the
  # one PAM unlocked at login; that one then aborts (2 of 7 boots) and the
  # survivor asks for the password again. Run it as upstream intends: one
  # socket-activated daemon that PAM unlocks over its control socket.
  security.wrappers.gnome-keyring-daemon.source = lib.mkForce "${
    pkgs.gnome-keyring.overrideAttrs (old: {
      mesonFlags = lib.remove "-Dsystemd=disabled" old.mesonFlags;
      buildInputs = old.buildInputs ++ [ pkgs.systemd ];
    })
  }/bin/gnome-keyring-daemon";
  systemd.user.sockets.gnome-keyring-daemon = {
    wantedBy = [ "sockets.target" ];
    socketConfig = {
      ListenStream = "%t/keyring/control";
      DirectoryMode = "0700";
    };
  };
  systemd.user.services.gnome-keyring-daemon = {
    requires = [ "gnome-keyring-daemon.socket" ];
    serviceConfig = {
      # The wrapper adds cap_ipc_lock, so secrets stay out of swap.
      ExecStart = "/run/wrappers/bin/gnome-keyring-daemon --foreground --components=pkcs11,secrets --control-directory=%t/keyring";
      Restart = "on-failure";
    };
  };

  # xkbcli: the layout-retype extension (chezmoi) reads key tables from it.
  # Must be on gnome-shell's PATH, hence system-wide.
  # gsconnect: see networking.firewall below.
  environment.systemPackages = [
    pkgs.libxkbcommon
    pkgs.gnomeExtensions.gsconnect
  ];

  services.gnome.core-apps.enable = false;
  services.gnome.core-developer-tools.enable = false;
  services.gnome.games.enable = false;
  services.gnome.sushi.enable = true;
  services.gnome.gnome-online-accounts.enable = true;
  # services.gnome.gnome-keyring.enable = lib.mkDefault false;
  # No SSH agent: it can't ask for a FIDO PIN in the terminal, so verify-required
  # keys fail through it. ssh reads the key files and prompts itself.
  services.gnome.gcr-ssh-agent.enable = false;

  # GSConnect without programs.kdeconnect: that module opens 1714-1764 on
  # every interface (home LAN, but also any café or hotel Wi-Fi), with no
  # option to narrow it. Here they're open on the tailnet only; the phone
  # adds the laptop by its Tailscale IP (KDE Connect → Add devices by IP),
  # since broadcast discovery doesn't cross Tailscale. The package is in
  # environment.systemPackages above.
  networking.firewall.interfaces."tailscale0" = rec {
    allowedTCPPortRanges = [
      {
        from = 1714;
        to = 1764;
      }
    ];
    allowedUDPPortRanges = allowedTCPPortRanges;
  };

  home-manager.users.${username} =
    { pkgs, ... }:
    {
      imports = [
        "${inputs.godbus-monitor}/godbus-monitor.nix"
      ];

      services.godbus-monitor =
        let
          caffeineStateFile = "/tmp/.caffeine-was-enabled-${username}";
          script = cmd: [
            "sh"
            "-c"
            cmd
          ];
        in
        {
          enable = true;

          triggers = [
            {
              name = "on-lock";
              bus = "system";
              sender = "org.freedesktop.login1";
              interface = "org.freedesktop.login1.Session";
              property = "LockedHint";
              operator = "==";
              expected_value = "true";
              only_on_change = true;
              # debounce_ms = 500;
              argv = script ''
                # Reset the keyboard layout as the shield starts falling
                ${pkgs.glib}/bin/gdbus call --session --dest org.gnome.Shell \
                                            --object-path /dev/galets/gkr \
                                            --method dev.galets.gkr.reset

                ${pkgs.playerctl}/bin/playerctl -a -i GSConnect pause

                # Save the caffeine state
                ${pkgs.coreutils}/bin/rm -f "${caffeineStateFile}"

                if [ "$(${pkgs.dconf}/bin/dconf read /org/gnome/shell/extensions/caffeine/cli-toggle)" = "true" ]; then
                  ${pkgs.coreutils}/bin/touch "${caffeineStateFile}"
                fi
                ${pkgs.dconf}/bin/dconf write /org/gnome/shell/extensions/caffeine/cli-toggle false
              '';
            }
            {
              name = "on-unlock";
              bus = "system";
              sender = "org.freedesktop.login1";
              interface = "org.freedesktop.login1.Session";
              property = "LockedHint";
              operator = "==";
              expected_value = "false";
              only_on_change = true;
              # debounce_ms = 500;
              argv = script ''
                # Restore the caffeine state
                if [ -f "${caffeineStateFile}" ]; then
                  ${pkgs.dconf}/bin/dconf write /org/gnome/shell/extensions/caffeine/cli-toggle true
                  ${pkgs.coreutils}/bin/rm -f "${caffeineStateFile}"
                fi
              '';
            }
          ];
        };

      # Explicit dconf entries - GNOME Wayland reads these
      dconf.settings = lib.listToAttrs customKeybindings // {
        "org/gnome/desktop/input-sources" = {
          xkb-options = [ "fkeys:basic_13-24" ];
          sources = [
            (lib.gvariant.mkTuple [
              "xkb"
              "us+izvyk"
            ])
            (lib.gvariant.mkTuple [
              "xkb"
              "ru+izvyk"
            ])
          ];
        };

        "org/gnome/desktop/interface" = {
          clock-show-seconds = true;
          cursor-size = 24;
          cursor-theme = "Bibata-Modern-Classic";
          # enable-animations = true;
          accent-color = "teal";
          enable-hot-corners = false;
          show-battery-percentage = true;

          # Fonts
          font-name = "Iosevka Etoile Regular 13";
          document-font-name = "Literata 12";
          monospace-font-name = "Iosevka Curly 11";
        };
        "org/gnome/shell/app-switcher".current-workspace-only = true;
        "org/gnome/desktop/wm/preferences" = {
          button-layout = "appmenu:minimize,close";
          focus-mode = "sloppy";
        };
        "org/gnome/desktop/screensaver".lock-delay = lib.gvariant.mkUint32 30;
        "system/locale".region = "de_DE.UTF-8";
        "org/gnome/desktop/privacy" = {
          remove-old-trash-files = true;
          remove-old-temp-files = true;
          recent-files-max-age = lib.gvariant.mkInt32 30;
        };
        "org/gnome/desktop/wm/keybindings" = {
          close = [ "<Super>q" ];
          cycle-windows = [ ];
          cycle-windows-backward = [ ];
          # Every window on the physical Alt+Tab (Ctrl+Tab: keyd swaps Ctrl and
          # Alt), apps on Super+Tab, the current app's windows on Super+`.
          # GNOME's defaults also put the last two on Alt.
          switch-windows = [ "<Control>Tab" ];
          switch-windows-backward = [ "<Shift><Control>Tab" ];
          switch-applications = [ "<Super>Tab" ];
          switch-applications-backward = [ "<Shift><Super>Tab" ];
          switch-group = [ "<Super>Above_Tab" ];
          switch-group-backward = [ "<Shift><Super>Above_Tab" ];
          toggle-fullscreen = [ "F11" ];
          # Window placement on Super+H/J/K/L instead of the arrows, the same on
          # every keyboard. H/L tile and K maximizes, each toggling back; J hides.
          maximize = [ ];
          unmaximize = [ ];
          toggle-maximized = [ "<Super>k" ];
          minimize = [ "<Super>j" ];
          # With two layouts, backward is the same as Super+Space.
          switch-input-source-backward = [ ];
          # Like Super+H/J/K/L, in place of the default Super+Shift+arrows.
          move-to-monitor-left = [ "<Super><Shift>h" ];
          move-to-monitor-down = [ "<Super><Shift>j" ];
          move-to-monitor-up = [ "<Super><Shift>k" ];
          move-to-monitor-right = [ "<Super><Shift>l" ];
        };
        "org/gnome/shell/keybindings" = {
          screenshot = [ "Print" ];
          show-screenshot-ui = [ "<Shift>Print" ];
          # The app grid's Super+A goes to notifications and the calendar, whose
          # default Super+V is the clipboard.
          toggle-application-view = [ ];
          toggle-message-tray = [ "<Super>a" ];
          # The brightness keys (laptop Fn, IQUNIX Space+1/2) use the brightness
          # script like the mouse (customKeybindings), so they also reach the external
          # monitor under the pointer, in the lock screen too.
          screen-brightness-down = [ ];
          screen-brightness-up = [ ];
        };

        "org/gnome/settings-daemon/plugins/media-keys" = {
          # Lock alone: AltGr+L via keyd (input.nix). F21 is lock-and-sleep
          # (customKeybindings).
          screensaver = [ "F24" ];
          help = [ ];
          home = [ "<Super>e" ];
          www = [ "<Super>w" ];
          # The wheel (F14/F15) uses the volume script below. Cleared because dconf
          # keeps a key once set, and these would fire as well.
          volume-down-precise = [ ];
          volume-up-precise = [ ];
          custom-keybindings = map (k: "/${k.name}/") customKeybindings;
        };

        "org/gnome/mutter" = {
          workspaces-only-on-primary = false;
          experimental-features = [
            "scale-monitor-framebuffer"
            "variable-refresh-rate"
            "xwayland-native-scaling"
          ];
        };

        "org/gnome/mutter/keybindings" = {
          toggle-tiled-left = [ "<Super>h" ];
          toggle-tiled-right = [ "<Super>l" ];
        };
        # "org/gnome/shell/extensions/clipboard-indicator".excluded-apps = [
        #   "org.keepassxc.KeePassXC"
        # ];
        "org/gnome/shell" = {
          always-show-log-out = true;
          disable-extension-version-validation = false;
          disable-user-extensions = false;
          enabled-extensions = [
            "caffeine@patapon.info"
            # "clipboard-indicator@tudmotu.com"
            "disconnect-wifi@kgshank.net"
            "do-not-disturb-while-screen-sharing-or-recording@marcinjahn.com"
            "gsconnect@andyholmes.github.io"
            "middleclickclose@paolo.tranquilli.gmail.com"
            # "panel-corners@aunetx"
            "just-perfection-desktop@just-perfection"
            # "windowsNavigator@gnome-shell-extensions.gcampax.github.com"
            "color-picker@tuberry"
            "pip-on-top@rafostar.github.com"
            # "gocr@leonid.nasedkin"
            # "shotzy@SamkitJain660.github.io"
            # "copyous@boerdereinar.dev"
            "vicinae@dagimg-dot"
            "keyboard-reset@galets"
            "touchpad-gesture-customization@coooolapps.com"
            # From chezmoi; tells the brightness scripts which monitor the pointer is on
            "pointer-monitor@phil"
            # From chezmoi; AltGr+Space (F22 via keyd, input.nix) retypes in the other layout
            "layout-retype@phil"
            # From chezmoi; Yeelight light bar's rear light follows the Dell's top half
            "wall-light@phil"
          ];
        };
        "org/gnome/shell/extensions/just-perfection" = {
          activities-button = false;
          dash = false;
          top-panel-position = 1;
          window-demands-attention-focus = true;
          quick-settings-airplane-mode = false;
          search = false;
          window-preview-close-button = false;
          window-preview-caption = false;
          double-super-to-appgrid = false;
        };

        "org/gnome/shell/extensions/color-picker" = {
          enable-sound = false;
          enable-notify = true;
          enable-shortcut = true;
          color-picker-shortcut = [ "<Super>c" ];
          enable-systray = false;
          notify-style = 1;
        };

        "org/gnome/shell/extensions/vicinae" = {
          launcher-auto-close-focus-loss = true;
          show-status-indicator = false;
        };

        "org/gnome/settings-daemon/plugins/color" = {
          night-light-enabled = true;
          night-light-schedule-automatic = false;
        };
        "org/gnome/settings-daemon/plugins/power" = {
          power-button-action = "nothing";
          # gsd can only do a plain suspend; logind's IdleAction sleeps instead.
          sleep-inactive-ac-type = "nothing";
          sleep-inactive-battery-type = "nothing";
        };

        "org/gnome/desktop/session".idle-delay = 300;

        "org/gnome/shell/extensions/touchpad-gesture-customization" = {
          pinch-4-finger-gesture = "NONE";
          horizontal-swipe-3-fingers-gesture = "VOLUME_CONTROL";
          vertical-swipe-4-fingers-gesture = "OVERVIEW_NAVIGATION";
          pinch-3-finger-gesture = "NONE";
          volume-control-speed = 0.75;
        };
      };

      # 1. Your user-specific packages go here!
      home.packages = with pkgs; [
        # gnomeExtensions.paperwm
        gnomeExtensions.caffeine
        # gnomeExtensions.clipboard-indicator
        disconnect-wifi
        (withShell51 gnomeExtensions.do-not-disturb-while-screen-sharing-or-recording)
        gnomeExtensions.gsconnect
        # gnomeExtensions.windownavigator
        (withShell51 gnomeExtensions.pip-on-top)
        gnomeExtensions.color-picker
        # gnomeExtensions.gocr
        # gnomeExtensions.shotzy
        gnomeExtensions.copyous
        # gnomeExtensions.panel-corners
        gnomeExtensions.just-perfection
        gnomeExtensions.middle-click-to-close-in-overview
        # gnomeExtensions.simple-break-reminder
        gnomeExtensions.vicinae
        # It only resets by itself on ActiveChanged, so on-lock also calls it.
        gnomeExtensions.keyboard-reset
        gnomeExtensions.touchpad-gesture-customization

        nautilus
        file-roller # Adds extraction support back to Nautilus
        gnome-calculator
        gnome-calendar
      ];
    };
}
