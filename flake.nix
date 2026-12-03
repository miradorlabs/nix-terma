{
  description = "terma for Nix and Home Manager";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    nixpkgs-x86_64-darwin.url = "github:NixOS/nixpkgs/nixpkgs-26.05-darwin";
  };

  outputs =
    {
      self,
      nixpkgs,
      nixpkgs-x86_64-darwin,
    }:
    let
      inherit (nixpkgs) lib;
      termaSources = builtins.fromJSON (builtins.readFile ./sources.json);
      systems = builtins.attrNames termaSources.platforms;
      checkSystems = lib.remove "x86_64-darwin" systems;
      pkgsFor =
        system:
        if system == "x86_64-darwin" then
          import nixpkgs-x86_64-darwin {
            inherit system;
            config.allowDeprecatedx86_64Darwin = true;
          }
        else
          nixpkgs.legacyPackages.${system};
    in
    {
      packages = lib.genAttrs systems (
        system:
        let
          terma = (pkgsFor system).callPackage ./pkgs/terma.nix { };
        in
        {
          inherit terma;
          default = terma;
        }
      );

      overlays.default = final: _prev: {
        terma = final.callPackage ./pkgs/terma.nix { };
      };

      homeManagerModules = {
        terma = ./modules/home-manager/terma.nix;
        default = ./modules/home-manager/terma.nix;
      };

      lib = import ./lib/configs.nix { inherit lib; };

      checks = lib.genAttrs checkSystems (
        system:
        let
          pkgs = pkgsFor system;
          terma = self.packages.${system}.terma;
        in
        {
          package-version = terma.tests.version;
          no-wrapper = pkgs.callPackage ./checks/no-wrapper.nix { inherit terma; };
          declarative-drift = pkgs.callPackage ./checks/declarative-drift.nix {
            inherit terma;
            configs = self.lib;
          };
        }
      );
    };
}
