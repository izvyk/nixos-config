# Speaker correction, as PipeWire smart filters: apps keep playing to the
# real sink and WirePlumber slots the filter in front of it. Headphones,
# Bluetooth and other outputs bypass them.
{ pkgs, lib, ... }:

let
  # LSP: the Dolby chain. Calf: the saturator behind the virtual bass.
  lv2Packages = [
    pkgs.lsp-plugins
    pkgs.calf
  ];

  # Laptop speakers: Lenovo's own Dolby tuning for this exact codec
  # (ALC287, subsystem 17aa:380d), taken from the Windows audio driver and
  # converted at build time. Dolby/Lenovo data, so the repo (public) holds
  # only the hashes; nothing derived from it is committed.
  dolbyTuning =
    pkgs.runCommand "speaker-dolby-tuning"
      {
        converter = pkgs.fetchFromGitHub {
          owner = "antoinecellerier";
          repo = "speaker-tuning-to-easyeffects";
          rev = "98ccf07cf98406be15550e0741fc857fbf29d4e4";
          hash = "sha256-vA43CKeXLOiHH75FbOMIqBLLT/021roqsaYNIalEfMQ=";
        };
        # Realtek audio driver for 82A2, from Lenovo's update catalog
        # (download.lenovo.com/catalog/82A2_Win10.xml).
        driver = pkgs.fetchurl {
          url = "https://download.lenovo.com/consumer/mobiles/wesa04af40yga0.exe";
          hash = "sha256-or0jW4++dl8as5S71Q7ufKpNl8l8gCfrVC2ufMYQqDA=";
        };
        nativeBuildInputs = [
          pkgs.innoextract
          (pkgs.python3.withPackages (ps: [
            ps.numpy
            ps.scipy
          ]))
          pkgs.lilv # lv2info: the converter checks the conf against the plugins
          pkgs.pipewire # spa-json-dump: same check
        ];
        LV2_PATH = lib.makeSearchPath "lib/lv2" lv2Packages;
      }
      ''
        export HOME=$TMPDIR
        innoextract -s -d drv "$driver"
        xml=$(find drv -name 'DEV_0287_SUBSYS_17AA380D_PCI_SUBSYS_380D17AA.xml')

        # --volmax-slot output-gain: the default placement loses bass on this
        # model (upstream issue #44). virtual-bass (experimental, PipeWire
        # only): bass below ~94 Hz, which these speakers can't play, comes
        # back as harmonics the ear reads as bass.
        python3 "$converter/dolby_to_easyeffects.py" "$xml" \
          --volmax-slot output-gain --enable virtual-bass \
          --output-dir ee --irs-dir irs \
          --skip-ee-check --no-reload --skip-closing --no-color

        python3 "$converter/ee_to_pipewire.py" ee/Dolby-Balanced.json \
          --irs-dir irs --pipewire-confd-dir "$out/share/pipewire/pipewire.conf.d" \
          --target-sink alsa_output.pci-0000_03_00.6.HiFi__Speaker__sink \
          --speaker-port-hook off --skip-next-steps --no-color

        # The chain came out 3.7 dB quieter (A-weighted, on music) than no
        # filter, and quieter sounded worse in an A/B by ear; level-matched it
        # sounded better. Make it up in front of the final limiter, which
        # holds the peaks at -1 dBFS.
        conf=$out/share/pipewire/pipewire.conf.d/Dolby_Balanced.conf
        sed -i '/name = "limiter"/,/}/ s/^\( *g_in = \)1$/\11.531/' "$conf"
        grep -q 'g_in = 1.531' "$conf"

        # A smart filter's sink would show up in GNOME as an output of its
        # own, and picking it breaks routing when the filter goes away.
        # pipewire-pulse lists only nodes of class exactly Audio/Sink, while
        # WirePlumber links Audio/Sink/Internal like any sink: hidden from
        # GNOME, still in front of the speaker.
        sed -i 's|media.class = "Audio/Sink"$|media.class = "Audio/Sink/Internal"|' "$conf"
        grep -q 'Audio/Sink/Internal' "$conf"
      '';
in
{
  services.pipewire.extraLv2Packages = lv2Packages;
  services.pipewire.configPackages = [ dolbyTuning ];
}
