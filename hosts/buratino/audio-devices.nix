# Audio device names and the WH-XB900N's microphone.
{ pkgs, ... }:

let
  xb900n = "38:18:4C:17:29:6C";
  xb900nCard = "bluez_card.38_18_4C_17_29_6C";

  # GNOME labels hardware outputs and inputs "<port> – <card>". The card part
  # is device.description (rules below). The port part is the ALSA UCM
  # device's Comment, which no PipeWire or WirePlumber setting overrides;
  # HDMI's is "HDMI / DisplayPort <n> Output". A copy of the UCM files with
  # that one line changed, handed only to PipeWire and WirePlumber (alsa-lib
  # reads ALSA_CONFIG_UCM2), makes it "Speaker <n> – Monitor" without
  # rebuilding alsa-lib and everything on top of it. The monitor's own name
  # (from ELD) only reaches port properties GNOME doesn't show.
  ucm = pkgs.alsa-ucm-conf.overrideAttrs (old: {
    postPatch = (old.postPatch or "") + ''
      substituteInPlace ucm2/codecs/hda/hdmi.conf --replace-fail \
        'Comment "HDMI / DisplayPort ''${var:__Number} Output"' \
        'Comment "Speaker ''${var:__Number}"'
    '';
  });
  ucmEnv.ALSA_CONFIG_UCM2 = "${ucm}/share/alsa/ucm2";
in
{
  systemd.user.services.pipewire.environment = ucmEnv;
  systemd.user.services.wireplumber.environment = ucmEnv;

  services.pipewire.wireplumber.extraConfig."50-device-names" = {
    "monitor.alsa.rules" = [
      {
        matches = [ { "device.name" = "alsa_card.pci-0000_03_00.6"; } ];
        actions.update-props."device.description" = "Laptop";
      }
      {
        matches = [ { "device.name" = "alsa_card.pci-0000_03_00.1"; } ];
        actions.update-props."device.description" = "Monitor";
      }
    ];
    "monitor.bluez.rules" = [
      {
        matches = [ { "device.name" = xb900nCard; } ];
        actions.update-props = {
          "device.description" = "WH-XB900N";
          # Profiles PipeWire connects itself if the device didn't. Empty by
          # default, and the headphones bring up only HFP on their own when
          # PipeWire restarts under a live connection, leaving no A2DP.
          "bluez5.auto-connect" = [ "a2dp_sink" ];
        };
      }
    ];
  };

  # The WH-XB900N's headset mode (HFP) is never wanted: its microphone is
  # poor. WirePlumber offers every headset-capable Bluetooth device as an
  # input through a loopback source, and switches the device to the headset
  # profile as soon as anything records from that source. Neither PipeWire
  # nor WirePlumber can drop HFP for a single device (bluez5.roles is global,
  # and the Jabra and the Liberty 4 NC need it), so this hook skips creating
  # that source for the XB900N alone: no microphone in the input list, and
  # nothing to trigger the switch. The headset profile can still be picked
  # by hand.
  services.pipewire.wireplumber.extraScripts."local/bluez-no-headset-mic.lua" = ''
    log = Log.open_topic ("s-monitors-bluez")

    SimpleEventHook {
      name = "local/bluez-no-headset-mic",
      before = "monitor/bluez/create-loopback-node",
      interests = {
        EventInterest {
          Constraint { "event.type", "=", "create-bluez-device-loopback-node" },
        },
      },
      execute = function (event)
        local device = event:get_subject ()
        if device.properties ["api.bluez5.address"] == "${xb900n}" then
          log:info (device, "no headset microphone for this device")
          event:stop_processing ()
        end
      end
    }:register ()
  '';
  services.pipewire.wireplumber.extraConfig."50-bluez-no-headset-mic" = {
    "wireplumber.components" = [
      {
        name = "local/bluez-no-headset-mic.lua";
        type = "script/lua";
        provides = "custom.bluez-no-headset-mic";
      }
    ];
    "wireplumber.profiles".main."custom.bluez-no-headset-mic" = "required";
  };
}
