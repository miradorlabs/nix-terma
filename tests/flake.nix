{
  description = "Home Manager tests for nix-terma";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nix-terma = {
      url = "path:..";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      nixpkgs,
      home-manager,
      nix-terma,
      ...
    }:
    let
      inherit (nixpkgs) lib;
      systems = [
        "x86_64-linux"
        "aarch64-linux"
        "aarch64-darwin"
      ];
      evalFor =
        system:
        import ./home-manager-eval.nix {
          inherit lib home-manager nix-terma;
          pkgs = nixpkgs.legacyPackages.${system};
        };
    in
    {
      checks = lib.genAttrs systems (system: (evalFor system).checks);

      packages = lib.genAttrs systems (
        system:
        let
          qa = (evalFor system).qa;
        in
        {
          qa-activation = (qa 1).activationPackage;
          qa-activation-2 = (qa 2).activationPackage;
          qa-activation-3 = (qa 3).activationPackage;
        }
      );

      qa = lib.genAttrs systems (system: {
        gen1 = (evalFor system).qa 1;
        gen2 = (evalFor system).qa 2;
        gen3 = (evalFor system).qa 3;
      });
    };
}
