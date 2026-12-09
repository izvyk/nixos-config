# Audio device names and the WH-XB900N's microphone.
{ ... }:

let
  xb900n = "38:18:4C:17:29:6C";
  xb900nCard = "bluez_card.38_18_4C_17_29_6C";
in
{
  # GNOME labels hardware outputs and inputs "<port> – <card>". The port part
  # (Speaker, Digital Microphone, HDMI / DisplayPort 1 Output) comes from
  # ALSA UCM and can't be renamed here; the card part can.
  services.pipewire.wireplumber.extraConfig."50-device-names" = {
    "monitor.alsa.rules" = [
      {
        matches = [ { "device.name" = "alsa_card.pci-0000_03_00.6"; } ];
        actions.update-props."device.description" = "Laptop";
      }
      {
        matches = [ { "device.name" = "alsa_card.pci-0000_03_00.1"; } ];
        actions.update-props."device.description" = "Display";
      }
    ];
    "monitor.bluez.rules" = [
      {
        matches = [ { "device.name" = xb900nCard; } ];
        actions.update-props."device.description" = "WH-XB900N";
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
