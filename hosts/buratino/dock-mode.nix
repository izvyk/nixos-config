{
  pkgs,
  lib,
  username,
  inputs,
  ...
}:

let
  cameraUsbId = "1-4";
  audioPciId = "0000:03:00.6";
  authFile = "/sys/bus/usb/devices/${cameraUsbId}/authorized";

  dockLog = msg: ''${pkgs.util-linux}/bin/logger -t dock-mode "${msg}"'';

  reserveWrapper = pkgs.writeShellApplication {
    name = "audio-reserve-wrapper";
    text = ''
      CARD_NUM=$(${pkgs.gawk}/bin/awk -F'[][]' '/LaptopAudio/ {print $1}' /proc/asound/cards | ${pkgs.coreutils}/bin/tr -d ' ')

      if [ -z "$CARD_NUM" ]; then
        ${dockLog "could not resolve card number for ${audioPciId}"}
        exit 1
      fi

      ${dockLog "reserving Audio$CARD_NUM..."}
      exec ${pkgs.pipewire}/bin/pw-reserve -n "Audio$CARD_NUM" -r
    '';
  };

  cameraUnit = "dock-camera-off.service";
  systemctl = "${pkgs.systemd}/bin/systemctl";

  # dockInterceptorSrc = builtins.fetchGit {
  #   url = "https://github.com/izvyk/dock-monitor.git";
  #   rev = "62e078a64909610d69abf7d321bb22744fdbefa3";
  # };
in
{
  home-manager.users.${username} = {
    imports = [
      "${inputs.godbus-monitor}/godbus-monitor.nix"
    ];

    services.godbus-monitor = {
      enable = true;
      triggers = [
        {
          name = "dock-lid-closed";
          bus = "system";
          sender = "org.freedesktop.login1";
          interface = "org.freedesktop.login1.Manager";
          property = "LidClosed";
          operator = "==";
          expected_value = "true";
          only_on_change = true;
          # debounce_ms = 3000;
          argv = [
            "sh"
            "-c"
            ''
              # Docked if GNOME is holding a blocking handle-lid-switch inhibitor
              # (that's exactly what dock-monitor's isDockedByInhibitor checked).
              # Small retry loop: the inhibitor can appear a beat after LidClosed flips.
              for i in 1 2 3 4 5; do
                if ${pkgs.systemd}/bin/busctl call org.freedesktop.login1 \
                     /org/freedesktop/login1 org.freedesktop.login1.Manager ListInhibitors \
                     2>/dev/null | ${pkgs.gnugrep}/bin/grep -q '"handle-lid-switch[^"]*"[^]]*"block"'; then
                  ${pkgs.systemd}/bin/systemctl --user start dock-mode.service
                  exit 0
                fi
                ${pkgs.coreutils}/bin/sleep 0.2
              done
              # No inhibitor -> lid closed on battery, system is about to suspend. Leave as-is.
              exit 0
            ''
          ];
        }
        {
          name = "dock-lid-open";
          bus = "system";
          sender = "org.freedesktop.login1";
          interface = "org.freedesktop.login1.Manager";
          property = "LidClosed";
          operator = "==";
          expected_value = "false";
          only_on_change = true;
          # debounce_ms = 3000;
          argv = [
            "${pkgs.systemd}/bin/systemctl"
            "--user"
            "stop"
            "dock-mode.service"
          ];
        }
      ];
    };

    systemd.user.services.dock-mode = {
      Unit = {
        Description = "Dock mode: reserve laptop speakers&mic, unauthorize internal camera";
        # No After/BindsTo on graphical-session.target here -
        # this unit is purely reactive, started/stopped by dock-evaluate.
      };
      Service = {
        Type = "simple";
        ExecStartPre = "${systemctl} start ${cameraUnit}";
        ExecStart = lib.getExe reserveWrapper;
        ExecStopPost = "${systemctl} stop ${cameraUnit}";
        Restart = "on-failure";
        RestartSec = "1";

        NoNewPrivileges = true;
      };
      # Deliberately no Install section - never auto-started at boot,
      # only ever via `systemctl --user start/stop dock-mode.service`.
    };
  };

  # Active while docked: the internal camera is deauthorized (USB-level off).
  systemd.services.dock-camera-off = {
    description = "Dock mode: internal camera off";
    unitConfig.ConditionPathExists = authFile;
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${pkgs.bash}/bin/sh -c 'echo 0 > ${authFile}'";
      ExecStop = "${pkgs.bash}/bin/sh -c 'echo 1 > ${authFile}'";
    };
  };

  # dock-mode (a user unit) may start and stop exactly that unit, nothing else.
  security.polkit.extraConfig = ''
    polkit.addRule(function(action, subject) {
      if (action.id == "org.freedesktop.systemd1.manage-units" &&
          action.lookup("unit") == "${cameraUnit}" &&
          (action.lookup("verb") == "start" || action.lookup("verb") == "stop") &&
          subject.user == "${username}") {
        return polkit.Result.YES;
      }
    });
  '';

  # Stable device name
  services.udev.extraRules = ''
    SUBSYSTEM=="sound", KERNEL=="card*", KERNELS=="${audioPciId}", ATTR{id}!="LaptopAudio", ATTR{id}="LaptopAudio"
  '';
}
