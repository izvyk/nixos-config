# TEMPORARY test boot entry, not for master: boots without amdgpu, Plymouth or
# GNOME, on HPET, so that `modprobe amdgpu` can be watched for the TSC step
# (see tsc-clocksource.nix). Remove after the experiment.
{ lib, ... }:

{
  specialisation.tsc-probe.configuration = {
    system.nixos.tags = [ "tsc-probe" ];
    hardware.amdgpu.initrd.enable = lib.mkForce false;
    boot.plymouth.enable = lib.mkForce false;
    # Stops udev from autoloading it; an explicit `modprobe amdgpu` still works.
    boot.blacklistedKernelModules = [ "amdgpu" ];
    boot.kernelParams = [
      "clocksource=hpet"
      "systemd.unit=multi-user.target"
    ];
  };
}
