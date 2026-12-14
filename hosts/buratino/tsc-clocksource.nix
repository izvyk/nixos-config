# Keep the TSC as clocksource instead of falling back to HPET.
#
# Firmware bug, measured 2026-12-14 (tsc-probe experiments): once per boot, in
# about half of all boots, the TSC jumps forward by a fixed 7.74 ms. The RTC
# (own crystal) and HPET agree with each other, so it is the TSC that moves,
# and on all cores at once: afterwards every CPU's TSC is within 0.05 us of
# CPU 0's, and its rate is unchanged. It happens
# between ~1 and ~12 s after kernel start, apparently with the first deep
# package idle (it never came while a core was kept busy). The laptop gets no
# BIOS updates any more.
#
# The clocksource watchdog allows 250 us per 0.5 s, so it drops the TSC in
# those boots, and every clock_gettime() then costs 1.22 us instead of ~20 ns.
# The kernel disables the watchdog by itself on CPUs with TSC_ADJUST, which
# reveals firmware writes to the TSC; Zen 2 has constant_tsc and nonstop_tsc
# but not TSC_ADJUST. With tsc=nowatchdog the jump is a one-time 7.7 ms skip of
# the clock, which NTP absorbs. The cross-CPU TSC sync check at boot stays on.
#
# Workaround, not a fix: if the jump lands inside the kernel's 1 s TSC
# calibration window (about 10 of 91 boots), the calibration comes out
# 2099-2115 MHz instead of ~2096.06, a clock running up to 0.9% fast. The
# kernel has no parameter to pin the frequency (tsc_early_khz is refined
# again), and the watchdog is off now, so this unit checks the result and falls
# back to HPET in those boots, as before. Good boots refined to
# 2096.031-2096.081 MHz. dmesg is safe this early: the kernel log ring is 1 MiB
# and holds ~100 KB by the time the main system starts.
{ pkgs, ... }:

{
  boot.kernelParams = [ "tsc=nowatchdog" ];

  systemd.services.tsc-calibration-check = {
    description = "Fall back to HPET if the TSC calibration was disturbed";
    wantedBy = [ "sysinit.target" ];
    before = [ "sysinit.target" "time-set.target" "shutdown.target" ];
    conflicts = [ "shutdown.target" ];
    unitConfig.DefaultDependencies = false;
    serviceConfig = {
      Type = "oneshot";
      # Otherwise a later job that pulls in sysinit.target runs it again.
      RemainAfterExit = true;
    };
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
