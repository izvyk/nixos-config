# Cameras as PipeWire offers them (GNOME Snapshot, the camera portal that
# Firefox and others can use). Every camera here is USB (UVC), which the
# v4l2 monitor handles; the libcamera monitor only added a second copy of
# each. The laptop's infrared camera (face recognition) gives grey frames
# no call wants. Programs opening /dev/video* directly still see the kernel's
# names and all devices.
{ ... }:

{
  services.pipewire.wireplumber.extraConfig."50-cameras" = {
    "wireplumber.profiles".main."monitor.libcamera" = "disabled";
    # Matched on the node: the card name (api.v4l2.cap.card) isn't known yet
    # when the device is created, and media.class not yet when the node is.
    "monitor.v4l2.rules" = [
      {
        matches = [ { "api.v4l2.cap.card" = "Integrated Camera: Integrated I"; } ];
        actions.update-props."node.disabled" = true;
      }
      {
        matches = [ { "api.v4l2.cap.card" = "Integrated Camera: Integrated C"; } ];
        actions.update-props."node.description" = "Laptop Camera";
      }
      {
        matches = [ { "api.v4l2.cap.card" = "Pixel 8: Android Webcam"; } ];
        actions.update-props."node.description" = "Pixel 8";
      }
    ];
  };
}
