# The Pixel 8's microphone as an input, while the phone is plugged in as a
# USB webcam. Its microphone is far better than the laptop's or the
# headphones'.
#
# Plugging the phone in webcam mode starts phone-mic.service (udev, by the
# USB id that only webcam mode has); unplugging it or leaving webcam mode
# stops it. The service streams the phone's mic over adb with scrcpy into a
# loopback whose output is the "Pixel 8" input. The loopback's own input is
# class Audio/Sink/Internal, so it doesn't show up as an output in GNOME.
# Nothing is left in the device lists while the phone isn't there.
#
# Needs USB debugging on the phone, authorized for this computer once.
{ pkgs, ... }:

let
  # Pixel 8 in "USB webcam" mode: UVC plus ADB. Charging or file transfer
  # mode enumerate with other product ids.
  webcamVendor = "18d1";
  webcamProduct = "4eee";
  deviceUnit = "dev-pixel\\x2dwebcam.device";

  phoneMic = pkgs.writeShellScript "phone-mic" ''
    ${pkgs.pipewire}/bin/pw-loopback -n phone-mic \
      --capture-props='{ node.name = phone_mic_in media.class = Audio/Sink/Internal audio.position = [ FL FR ] node.passive = true }' \
      --playback-props='{ node.name = phone_mic node.description = "Pixel 8" media.class = Audio/Source audio.position = [ FL FR ] }' &

    # PIPEWIRE_PROPS is read by every PipeWire stream the process opens;
    # only the target is set, since SDL opens more than one. Without the
    # loopback, play nowhere rather than fall back to the speakers.
    export PIPEWIRE_PROPS='{ target.object = phone_mic_in node.dont-reconnect = true node.dont-fallback = true }'
    exec ${pkgs.scrcpy}/bin/scrcpy --select-usb --no-video --no-window --no-control \
      --audio-source=mic --require-audio
  '';
in
{
  # adb's default USB backend fails on the Pixel in webcam mode ("usb_read
  # ... errno 71"); the libusb one works. Set for everything, so a manual
  # adb server started first doesn't break the service either.
  environment.variables.ADB_LIBUSB = "1";

  services.udev.extraRules = ''
    SUBSYSTEM=="usb", ENV{DEVTYPE}=="usb_device", ATTR{idVendor}=="${webcamVendor}", ATTR{idProduct}=="${webcamProduct}", TAG+="systemd", ENV{SYSTEMD_ALIAS}="/dev/pixel-webcam", ENV{SYSTEMD_USER_WANTS}+="phone-mic.service"
  '';

  systemd.user.services.phone-mic = {
    description = "Pixel 8 microphone as a PipeWire source";
    bindsTo = [ deviceUnit ];
    # pw-loopback dies with PipeWire; come back with it
    partOf = [ "pipewire.service" ];
    after = [
      deviceUnit
      "pipewire.service"
    ];
    path = [ pkgs.android-tools ]; # scrcpy runs adb
    environment = {
      ADB_LIBUSB = "1";
      SDL_AUDIO_DRIVER = "pipewire";
    };
    serviceConfig = {
      # Until adb has the phone (it may not be authorized yet right after
      # plugging in), so the "Pixel 8" input doesn't come and go with every
      # failed attempt. adb shares one server per user: one started without
      # ADB_LIBUSB (an old shell) never sees the phone in webcam mode, and
      # this waits until it is gone.
      ExecStartPre = "${pkgs.android-tools}/bin/adb wait-for-usb-device";
      TimeoutStartSec = "infinity";
      ExecStart = phoneMic;
      Restart = "on-failure";
      RestartSec = 5;
    };
    unitConfig.StartLimitIntervalSec = 0;
  };
}
