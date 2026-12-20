{
  description = "NixOS multi-host setup";

  inputs = {
    nixpkgs-stable.url = "github:nixos/nixpkgs/nixos-26.11";
    nixpkgs-unstable.url = "github:nixos/nixpkgs/nixos-unstable";

    agenix = {
      url = "github:ryantm/agenix";
      inputs.nixpkgs.follows = "nixpkgs-stable";
    };

    home-manager = {
      url = "github:nix-community/home-manager/release-26.11";
      inputs.nixpkgs.follows = "nixpkgs-stable";
    };

    # Weekly prebuilt nix-index database: building it locally takes long and a
    # lot of RAM.
    nix-index-database = {
      url = "github:nix-community/nix-index-database";
      inputs.nixpkgs.follows = "nixpkgs-stable";
    };

    # Secure Boot (modules/secure-boot.nix). Not in nixpkgs; pinned to a release tag.
    lanzaboote = {
      url = "github:nix-community/lanzaboote/v1.2.0";
      inputs.nixpkgs.follows = "nixpkgs-stable";
    };

    # Declarative KVM guests (tortila: mini-lab).
    microvm = {
      url = "github:microvm-nix/microvm.nix";
      inputs.nixpkgs.follows = "nixpkgs-stable";
    };

    # tortila: casting filter bot (hosts/tortila/casting-filter.nix).
    casting-filter = {
      url = "github:izvyk/telegram-acting-filter-bot";
      inputs.nixpkgs.follows = "nixpkgs-stable";
    };

    godbus-monitor = {
      url = "github:izvyk/godbus-monitor";
      flake = false;
    };

    # tortila: the Hermes Agent boxes (hosts/tortila/hermes.nix).
    # Upstream's NixOS module; pinned to a release tag. Its own nixpkgs: the
    # package is built and tested against it. home-manager is only for its
    # checks.
    hermes-agent = {
      url = "github:NousResearch/hermes-agent/v1.0.7";
      inputs.home-manager.follows = "home-manager";
    };
  };

  outputs =
    {
      self,
      nixpkgs-stable,
      nixpkgs-unstable,
      ...
    }@inputs:
    {
      nixosConfigurations = {
        buratino = nixpkgs-stable.lib.nixosSystem {
          system = "x86_64-linux";
          specialArgs = { inherit inputs; };
          modules = [ ./hosts/buratino ];
        };

        tortila = nixpkgs-stable.lib.nixosSystem {
          system = "x86_64-linux";
          specialArgs = { inherit inputs; };
          modules = [ ./hosts/tortila ];
        };
      };
    };
}
