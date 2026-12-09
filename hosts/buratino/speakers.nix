# Laptop speakers: Lenovo's own Dolby tuning for this exact codec (ALC287,
# subsystem 17aa:380d), taken from the Windows audio driver and converted at
# build time. Dolby/Lenovo data, so the repo (public) holds only the hashes;
# nothing derived from it is committed.
#
# The filter graph runs inside the speaker sink itself (audioconvert's
# filter-graph, set by WirePlumber's node.filter-graph.rules): no extra node,
# nothing new in GNOME, and it goes away with the sink when dock mode
# reserves the card. Headphones, Bluetooth and HDMI are other sinks.
{ pkgs, lib, ... }:

let
  speakerSink = "alsa_output.pci-0000_03_00.6.HiFi__Speaker__sink";

  # LSP: the Dolby chain. Calf: the saturator behind the virtual bass.
  # PipeWire itself loads them, since the graph runs in the sink.
  lv2Packages = [
    pkgs.lsp-plugins
    pkgs.calf
  ];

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
          pkgs.pipewire # spa-json-dump: same check, and the conversion below
          pkgs.jq
        ];
        LV2_PATH = lib.makeSearchPath "lib/lv2" lv2Packages;
        inherit speakerSink;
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

        # The converter writes a filter-chain conf; only its filter graph is
        # used. The .irs it references stays in $out/share/speaker-dolby.
        python3 "$converter/ee_to_pipewire.py" ee/Dolby-Balanced.json \
          --irs-dir irs --pipewire-confd-dir "$out/share/speaker-dolby" \
          --target-sink "$speakerSink" \
          --speaker-port-hook off --skip-next-steps --no-color
        conf=$out/share/speaker-dolby/Dolby_Balanced.conf

        # The chain came out 3.7 dB quieter (A-weighted, on music) than no
        # filter, and quieter sounded worse in an A/B by ear; level-matched it
        # sounded better. Make it up in front of the final limiter, which
        # holds the peaks at -1 dBFS.
        sed -i '/name = "limiter"/,/}/ s/^\( *g_in = \)1$/\11.531/' "$conf"
        grep -q 'g_in = 1.531' "$conf"

        mkdir -p $out/share/wireplumber/wireplumber.conf.d
        spa-json-dump "$conf" | jq --arg sink "$speakerSink" '{
          "node.filter-graph.rules": [ {
            matches: [ { "node.name": $sink } ],
            actions: {
              "create-filter-graph": [ .["context.modules"][0].args["filter.graph"] ]
            }
          } ]
        }' > $out/share/wireplumber/wireplumber.conf.d/90-speaker-dolby.conf
      '';
in
{
  services.pipewire.extraLv2Packages = lv2Packages;
  services.pipewire.wireplumber.configPackages = [ dolbyTuning ];
}
