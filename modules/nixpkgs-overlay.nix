# Shared nixpkgs customization for all hosts, as a single overlay:
# - `pkgs.unstable.*` for cherry-picking from unstable
# - wrapped agenix CLI that uses the system identity key
# - build fixes for nixpkgs-stable (python openexr)
{
  inputs,
  ...
}:

{
  nixpkgs.overlays = [
    (final: prev: {
      unstable = import inputs.nixpkgs-unstable {
        system = prev.stdenv.hostPlatform.system;
        inherit (prev) config;
      };

      agenix = final.writeShellScriptBin "agenix" ''
        exec ${
          inputs.agenix.packages.${final.stdenv.hostPlatform.system}.default
        }/bin/agenix -i /etc/ssh/ssh_host_ed25519_key "$@"
      '';

      # openexr 3.5.4 (nixos-26.11 of 2026-12-08) pins its build tools
      # (build==1.6.1, scikit-build-core==1.1.1), newer than nixpkgs has, so
      # the Python bindings don't build and immich-ml (pillow-jxl-plugin)
      # with them. The older ones build it fine. Drop once nixpkgs fixes it.
      pythonPackagesExtensions = prev.pythonPackagesExtensions ++ [
        (pyfinal: pyprev: {
          openexr = pyprev.openexr.overridePythonAttrs (old: {
            postPatch = (old.postPatch or "") + ''
              sed -i '/^requires = /s/[=><]=[0-9.]*//g' pyproject.toml
            '';
          });
        })
      ];
    })
  ];
}
