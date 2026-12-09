# Audio device names, hiding outputs and inputs that have nothing plugged
# in, and the WH-XB900N's microphone.
{ config, pkgs, ... }:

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

  # Programs other than GNOME (Firefox, pavucontrol, ...) show the node
  # description, which WirePlumber builds as "<card> <port> [<ELD model>]
  # (Stereo)". This makes it GNOME's "<port> – <card>", keeping the model:
  # "Speaker 1 – Monitor [DELL S2725QC]". GNOME itself can't show the model;
  # it only reaches port properties GNOME ignores. Patched from the installed
  # WirePlumber's own script, so an upstream change fails the build instead
  # of silently dropping the patch.
  nodeNames = pkgs.runCommand "wireplumber-node-names" { } ''
    dir=$out/share/wireplumber/scripts/monitors
    mkdir -p $dir
    cp ${config.services.pipewire.wireplumber.package}/share/wireplumber/scripts/monitors/alsa.lua $dir/
    chmod u+w $dir/alsa.lua
    substituteInPlace $dir/alsa.lua \
      --replace-fail 'desc = desc .. " " .. profile_desc' \
                     'desc = profile_desc .. " – " .. desc' \
      --replace-fail 'desc = desc .. hdmiUCMChannelSuffix(profile, properties)' \
                     '-- (no channel suffix)'
  '';
in
{
  systemd.user.services.pipewire.environment = ucmEnv;
  systemd.user.services.wireplumber.environment = ucmEnv;
  services.pipewire.wireplumber.configPackages = [ nodeNames ];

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
      {
        # As GNOME shows it: the sink's port is "Headphones".
        matches = [ { "node.name" = "bluez_output.38_18_4C_17_29_6C.1"; } ];
        actions.update-props."node.description" = "Headphones – WH-XB900N";
      }
    ];
  };

  # Outputs and inputs with nothing plugged in disappear from every program:
  # an HDMI output without a display, the headset jack's microphone without
  # a headset. ALSA (UCM) keeps their nodes in the profile regardless, and no
  # setting hides a node, so this script takes away clients' access to a
  # node while every route (port) its profile device has is unavailable, and
  # gives it back when one becomes available. GNOME already hides them; this
  # is for Firefox and the rest. WirePlumber itself, and sandboxed clients
  # whose access the portal and flatpak scripts manage, are left alone.
  services.pipewire.wireplumber.extraScripts."local/hide-unavailable-nodes.lua" = ''
    cutils = require ("common-utils")
    log = Log.open_topic ("s-node")

    -- bound id -> object.serial of each node currently hidden. The serial
    -- identifies the node after removal, when its bound id is gone and may
    -- be reused by another object.
    hidden = {}

    clients_om = ObjectManager { Interest { type = "client" } }

    function isManaged (client)
      local p = client.properties
      if p ["wireplumber.daemon"] then
        return false
      end
      local access = p ["pipewire.access"]
      return access == nil or access == "unrestricted" or access == "default"
    end

    function setVisible (id, visible)
      for client in clients_om:iterate () do
        if isManaged (client) then
          client:update_permissions { [id] = visible and Perm.ALL or Perm.NONE }
        end
      end
    end

    -- profile device indices whose routes in the active profile are all
    -- unavailable
    function unavailableDevices (device)
      local profile = nil
      for p in device:iterate_params ("Profile") do
        profile = cutils.parseParam (p, "Profile")
      end
      local result = {}
      if not profile then
        return result
      end
      local seen, available = {}, {}
      for p in device:iterate_params ("EnumRoute") do
        local route = cutils.parseParam (p, "EnumRoute")
        if route and route.profiles and route.devices and
            cutils.arrayContains (route.profiles, profile.index) then
          for _, d in ipairs (route.devices) do
            seen [d] = true
            if route.available ~= "no" then
              available [d] = true
            end
          end
        end
      end
      for d in pairs (seen) do
        if not available [d] then
          result [d] = true
        end
      end
      return result
    end

    function refresh (device)
      if device.properties ["device.api"] ~= "alsa" then
        return
      end
      local unavailable = unavailableDevices (device)
      local nodes_om = cutils.get_object_manager ("node")
      for node in nodes_om:iterate {
        Constraint { "device.id", "=", tostring (device ["bound-id"]), type = "pw" },
      } do
        local id = node ["bound-id"]
        local d = tonumber (node.properties ["card.profile.device"])
        local hide = d ~= nil and unavailable [d] == true
        if hide ~= (hidden [id] ~= nil) then
          log:info (node, (hide and "hiding " or "showing ") ..
              tostring (node.properties ["node.name"]))
          setVisible (id, not hide)
          hidden [id] = hide and node.properties ["object.serial"] or nil
        end
      end
    end

    SimpleEventHook {
      name = "local/hide-unavailable-nodes/device",
      interests = {
        EventInterest {
          Constraint { "event.type", "=", "device-params-changed" },
        },
        EventInterest {
          Constraint { "event.type", "=", "device-added" },
        },
      },
      execute = function (event)
        refresh (event:get_subject ())
      end
    }:register ()

    SimpleEventHook {
      name = "local/hide-unavailable-nodes/node",
      interests = {
        EventInterest {
          Constraint { "event.type", "=", "node-added" },
          Constraint { "device.api", "=", "alsa" },
        },
      },
      execute = function (event)
        local node = event:get_subject ()
        local device_id = tonumber (node.properties ["device.id"])
        if not device_id then
          return
        end
        local devices_om = cutils.get_object_manager ("device")
        local device = devices_om:lookup {
          Constraint { "bound-id", "=", device_id, type = "gobject" },
        }
        if device then
          refresh (device)
        end
      end
    }:register ()

    SimpleEventHook {
      name = "local/hide-unavailable-nodes/node-removed",
      interests = {
        EventInterest {
          Constraint { "event.type", "=", "node-removed" },
        },
      },
      execute = function (event)
        local serial = event:get_subject ().properties ["object.serial"]
        for id, s in pairs (hidden) do
          if s == serial then
            hidden [id] = nil
          end
        end
      end
    }:register ()

    -- clients that connect later don't see what is hidden either
    clients_om:connect ("object-added", function (_, client)
      if isManaged (client) then
        for id in pairs (hidden) do
          client:update_permissions { [id] = Perm.NONE }
        end
      end
    end)
    clients_om:activate ()
  '';
  services.pipewire.wireplumber.extraConfig."50-hide-unavailable-nodes" = {
    "wireplumber.components" = [
      {
        name = "local/hide-unavailable-nodes.lua";
        type = "script/lua";
        provides = "custom.hide-unavailable-nodes";
      }
    ];
    "wireplumber.profiles".main."custom.hide-unavailable-nodes" = "required";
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
