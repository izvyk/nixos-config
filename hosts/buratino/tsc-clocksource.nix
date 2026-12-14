# Keep the TSC as clocksource instead of falling back to HPET.
#
# Early in boot the TSC and the chipset timers (HPET and ACPI PM timer, both
# in the FCH) sometimes disagree by a fixed few ms in one step: 7.74 ms since
# kernel 7.0.12, 1.7 ms before. Usually it lands 0.2-1.2 s after amdgpu
# initialises; it was never seen after boot (91 boots up to 2026-12-14). The
# clocksource watchdog allows 250 us per 0.5 s, so it drops the TSC in about
# 60% of boots, and every clock_gettime() then costs 1.22 us instead of
# ~20 ns. Measured against NTP, the TSC itself runs at a steady 2096.09 MHz.
#
# tsc=nowatchdog is what the kernel does by itself on CPUs with TSC_ADJUST;
# Zen 2 has constant_tsc and nonstop_tsc but lacks that flag. The cross-CPU
# TSC sync check at boot stays on. Either way, a step during boot only moves
# the clock once, which NTP corrects.
#
# Workaround, not a fix: if the step lands inside the kernel's 1 s TSC
# calibration window (11 of 91 boots), the calibration comes out 2099-2115
# MHz, about 0.8% off, more than NTP can slew (500 ppm). The kernel has no
# parameter to pin the frequency (tsc_early_khz is refined again), and the
# watchdog is off now, so this unit checks the result and falls back to HPET
# in those boots, as before. The 11 bad boots show no "Refined" line or one
# of 2099 MHz or more; good boots refined to 2096.031-2096.081 MHz.
{ pkgs, ... }:

{
  boot.kernelParams = [ "tsc=nowatchdog" ];

  systemd.services.tsc-calibration-check = {
    description = "Fall back to HPET if the TSC calibration was disturbed";
    wantedBy = [ "sysinit.target" ];
    before = [ "sysinit.target" "time-set.target" "shutdown.target" ];
    conflicts = [ "shutdown.target" ];
    unitConfig.DefaultDependencies = false;
    serviceConfig.Type = "oneshot";
    path = [ pkgs.util-linux pkgs.gnused ];
    script = ''
      cs=/sys/devices/system/clocksource/clocksource0/current_clocksource
      mhz=$(dmesg | sed -n 's/.*tsc: Refined TSC clocksource calibration: \([0-9.]*\) MHz.*/\1/p')
      case "$mhz" in
        2096.0[0-9][0-9] | 2096.1[0-4][0-9])
          echo "TSC calibration $mhz MHz is fine, clocksource $(cat $cs)"
          exit 0
          ;;
      esac
      echo "<4>TSC calibration ''${mhz:-missing} MHz, expected about 2096.06; switching to hpet"
      echo hpet > $cs
    '';
  };
}
