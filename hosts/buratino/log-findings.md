# buratino: journal findings (2026-12-02)

From the boot of 2026-12-01 13:49 and earlier boots back to 2026-11-08.
`[x]` = fixed in config (still to be confirmed after deploy), `[ ]` = open.

## Fixed in config

- [x] **Home Manager activation fails at every boot since the 26.11 upgrade (12-01).**
  `Existing file '~/.mozilla/native-messaging-hosts/com.vicinae.vicinae.json' would be clobbered`.
  vicinae-server writes that manifest itself at every start; HM's vicinae module also
  installs it for `stateVersion < 26.11`. All HM files stayed at the 11-27 generation,
  so vicinae 0.23.2 (26.05) kept running against 26.11 Mesa and crashed
  (`Failed to initialize graphics backend for OpenGL`, SIGABRT 12-01 16:55).
  Fix: `programs.vicinae.enableFirefoxIntegration = false` (home-manager.nix).
  Verify: `systemctl status home-manager-phil` is clean, `vicinae` runs 0.30.0.

- [x] **Laptop went back to sleep right after opening the lid** (12-01 17:56:05 → 17:56:07).
  The `suspend-on-display-off` trigger fired at 17:14:36.52 because the lid-close sleep
  turned the display off; the script was frozen 21 ms later, thawed after resume, and
  requested a new sleep. Any check-then-act in a freezable process has this gap, so the
  trigger is gone. Also caused the `Action suspend-then-hibernate already in progress` errors.
  Fix (gnome.nix, default.nix):
  - F21 (Escape held) runs `systemctl suspend-then-hibernate`; GNOME locks (animated)
    before every sleep and holds the sleep until it's locked. Same docked or not.
  - Idle: logind `IdleAction=suspend-then-hibernate`, `IdleActionSec=15s`, after GNOME
    marks the session idle at `idle-delay` (300 s). 15 s rather than less: right after a
    wake-up the session counts as idle until mutter resets its idle time.
  - Verify: F21 → lock animation → sleep; lid open → stays on the lock screen;
    5 min untouched → blank → sleep 15–30 s later.

- [x] **Idle sleep was a plain suspend that never hibernated.**
  gsd's `sleep-inactive-*-timeout=315` calls logind `Suspend` (gsd has no
  suspend-then-hibernate), e.g. 11-28 09:25 suspended until 12-01. Docked this happened
  too, despite the trigger's "keep running while docked" check.
  Fix: `sleep-inactive-ac-type`/`-battery-type = "nothing"`; logind's IdleAction sleeps instead.

- [x] **Dock-mode camera toggle never worked.**
  All 14 attempts (boots -3..0): `cam-(un)authorize: doas: not installed setuid`, because
  `dock-mode.service` has `NoNewPrivileges=true` (and `!` does nothing in a user unit).
  Fix (dock-mode.nix): root unit `dock-camera-off.service` writes the camera's
  `authorized` file; a polkit rule lets phil `start`/`stop` only that unit; doas rules removed.
  Verify: docked, `cat /sys/bus/usb/devices/1-4/authorized` is `0`; undocked `1`.

- [x] **MX Master thumb gestures dead after hibernation** (`doas systemctl restart logid keyd`
  by hand on 11-09, 11-13, 11-19, 11-24, 12-02).
  Hibernation restore resets the receiver (usb 3-1.1.3, 046d:c548) in place: same hidraw
  node, no udev event, so logid never re-enables HID++ notifications / button diversion.
  keyd was fine (it follows the LogiOps Virtual Input via inotify).
  Fix (default.nix): `ATTR{power/persist}="0"` on the receiver, so the kernel re-enumerates
  it and logid sees a new device, as it already does after a re-plug.
  Verify: one hibernate cycle, thumb gestures work without a restart.
  Not covered: 11-13 (after a `nixos-rebuild switch`, receiver not reset) — restart by hand.

- [x] **keyd unit shown "failed" after every stop/restart.**
  keyd.c does `signal(SIGTERM, exit)`, so a clean stop exits 15.
  Fix: `SuccessExitStatus = [ 15 ]` (input.nix).

- [x] **bluetoothd: `Unknown key Enable for group General`.**
  BlueZ 5.87 has no such key; profiles are on by default (PipeWire registers A2DP endpoints).
  Fix: removed `General.Enable` (default.nix).

## Open

- [ ] **Hibernation often fails: `PM: hibernation: Error -12 creating image`.**
  About 10 failures since 11-16 (e.g. 11-21 23:34: needed 2240479 pages, 1788254 available),
  each followed by `Couldn't hibernate, will try to suspend again` — RAM and the LUKS key stay
  powered. Some followed by EBUSY or amdgpu `pci_pm_suspend returns -22`.
  The 11-05 setup (32 G swapfile, `image_size` 3.5 GiB, zswap off during hibernation,
  hosts/buratino/hibernate-prep.nix) is not enough.

- [ ] **Old boot entries** `/boot/loader/entries/nixos-generation-842..851.conf` (26.05, pre-lanzaboote).
  Lanzaboote doesn't manage that folder; logind re-parses them ~15× per boot
  (`is not a valid version`). Remove: `doas rm /boot/loader/entries/nixos-generation-8{42..51}.conf`.

- [ ] **amdgpu `failed to write reg 28b4 wait reg 28c6` flood** after some hibernation restores
  (148 lines after the 12-02 09:54 restore, kernel 7.3.6). Known upstream (kernel bug 219492).
  No new pstore crash records since 10-03.

- [ ] **keyd: `failed to set effective group to "keyd"`** at every start.
  Creating the group is not the fix: keyd then calls `setgid()` and exits if it fails, and the
  NixOS unit has no `CAP_SETGID` → crash loop. Harmless as is (socket stays `root:root 0660`).
  Proper fix would be in the nixpkgs keyd module.

- [ ] **gnome-shell `Failed to inhibit suspend: OperationInProgress`** (12-01 17:56:06), a side
  effect of the re-sleep above; should disappear with that fix.

- [ ] **`app-gnome-volume-*.scope: Failed with result 'resources'`** (12-02 10:41): the wheel
  volume script exits before systemd attaches its scope. Cosmetic.

## Checked, harmless

- [x] ACPI BIOS errors (`\_SB.PCI0.LPC0.EC0` not found) — firmware.
- [x] `i2c i2c-7: SMBus Timeout` at boot — piix4 probing an empty SMBus port for RAM SPD.
- [x] `amdgpu: psp gfx command LOAD_TA(0x1) failed` — common on Renoir.
- [x] kswapd `page allocation failure` during hibernation snapshot allocation; hibernation went on.
- [x] journald restart at switch-root — normal NixOS stage 2.
- [x] `GlobalShortcutsProvider` failure — greeter session shutting down.
- [x] `sound.target ... destructive` transaction at user-manager start; audio works.
- [x] NetworkManager/iwd `GetOrderedNetworks` and IPv4 forwarding `EAGAIN`; Wi-Fi works.
- [x] resolved `degraded feature set UDP instead of UDP+EDNS0` — router DNS.
- [x] gsd-media-keys cannot grab `hibernate` / `playback-repeat` accelerators.
- [x] geoclue (avahi not running), gsd-usb-protection (no USBGuard), accounts-daemon `/etc/tcb`, homed.
- [x] `bluetoothd: BAP requires ISO Socket` — LE Audio needs `KernelExperimental`; optional.
- [x] dbus-broker `Ignoring duplicate name` — services listed in several packages.
