# The Pixel 8's microphone as an input, while the phone is plugged in as a
# USB webcam. Its microphone is far better than the laptop's or the
# headphones'.
#
# Plugging the phone in webcam mode starts phone-mic.service (udev, by the
# USB id that only webcam mode has); unplugging it or leaving webcam mode
# stops it. The service streams the phone's mic over adb with scrcpy into a
# filter chain whose output is the "Pixel 8" input. The chain's own input is
# class Audio/Sink/Internal, so it doesn't show up as an output in GNOME.
# Nothing is left in the device lists while the phone isn't there.
#
# The chain, compared by ear 2026-12-10/12 against the alternatives:
# - scrcpy's plain "mic": full band, natural voice, but hiss and room noise,
#   and too quiet for calls (speech around -30 dBFS).
# - a high-pass at 80 Hz against rumble.
# - +16 dB, before the noise suppression: fed the raw level (room noise
#   around -50 dBFS), DeepFilterNet passed silence and typing untouched
#   until it had heard speech; at a normal level it removes them at once.
# - DeepFilterNet (neural noise suppression, full band at 48 kHz) removes
#   noise and typing. The phone's own call processing
#   (mic-voice-communication) does too, at no CPU cost, but sounds like a
#   phone call: it gates every pause and thins the voice. RNNoise is cheap
#   but sounded layered, like an old handset. DeepFilterNet costs about 40%
#   of one core while the phone is plugged in and any audio runs (the chain
#   joins whatever driver is running; node.passive doesn't stop that).
# - a lookahead limiter at -1 dB. With the gain above, the "Pixel 8"
#   slider has headroom: about 80% is +10 dB.
#
# Needs USB debugging on the phone, authorized for this computer once.
{ pkgs, ... }:

let
  # Pixel 8 in "USB webcam" mode: UVC plus ADB. Charging or file transfer
  # mode enumerate with other product ids.
  webcamVendor = "18d1";
  webcamProduct = "4eee";
  deviceUnit = "dev-pixel\\x2dwebcam.device";

  # Run as its own PipeWire client process, like the shipped
  # filter-chain.conf, so the nodes exist only while the service runs.
  filterChain = pkgs.writeText "phone-mic.conf" ''
    context.spa-libs = {
      audio.convert.* = audioconvert/libspa-audioconvert
      support.*       = support/libspa-support
    }
    context.modules = [
      { name = libpipewire-module-rt args = {} flags = [ ifexists nofail ] }
      { name = libpipewire-module-protocol-native }
      { name = libpipewire-module-client-node }
      { name = libpipewire-module-adapter }
      { name = libpipewire-module-filter-chain
        args = {
          node.description = "Pixel 8"
          media.name = "Pixel 8"
          filter.graph = {
            nodes = [
              { type = builtin
                name = highpass
                label = bq_highpass
                control = { "Freq" = 80 }
              }
              { type = builtin
                name = gain
                label = linear
                control = { "Mult" = 6.31 } # +16 dB
              }
              { type = ladspa
                name = denoise
                plugin = "${pkgs.deepfilternet}/lib/ladspa/libdeep_filter_ladspa.so"
                label = deep_filter_mono
                control = {
                  # It lowers its own buffer to zero after ~20 s of fast
                  # frames; then one slow frame is a 10 ms dropout. Keep
                  # two frames (20 ms) in reserve.
                  "Min Processing Buffer (frames)" = 2
                }
              }
              { type = ladspa
                name = limiter
                plugin = "${pkgs.ladspaPlugins}/lib/ladspa/fast_lookahead_limiter_1913.so"
                label = fastLookaheadLimiter
                control = {
                  "Input gain (dB)" = 0
                  "Limit (dB)" = -1
                  "Release time (s)" = 0.1
                }
              }
            ]
            links = [
              { output = "highpass:Out" input = "gain:In" }
              { output = "gain:Out" input = "denoise:Audio In" }
              { output = "denoise:Audio Out" input = "limiter:Input 1" }
            ]
            inputs = [ "highpass:In" ]
            outputs = [ "limiter:Output 1" ]
          }
          # The phone's mic is mono; one channel halves DeepFilterNet's CPU.
          audio.position = [ MONO ]
          capture.props = {
            node.name = phone_mic_in
            media.class = Audio/Sink/Internal
            node.passive = true
          }
          playback.props = {
            node.name = phone_mic
            node.description = "Pixel 8"
            media.class = Audio/Source
          }
        }
      }
    ]
  '';

  phoneMic = pkgs.writeShellScript "phone-mic" ''
    ${pkgs.pipewire}/bin/pipewire -c ${filterChain} &

    # PIPEWIRE_PROPS is read by every PipeWire stream the process opens;
    # only the target is set, since SDL opens more than one. Without the
    # filter chain, play nowhere rather than fall back to the speakers.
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
    # the filter chain dies with PipeWire; come back with it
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
