{
  description = "Houdini Club Penguin server, packaged with a NixOS module";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";

    # Only for its play-page templates; the rest of wand is the Docker setup.
    wand = {
      url = "github:solero/wand";
      flake = false;
    };
  };

  outputs = {
    self,
    nixpkgs,
    wand,
  }: let
    systems = ["x86_64-linux" "aarch64-linux" "aarch64-darwin" "x86_64-darwin"];
    forAll = f: nixpkgs.lib.genAttrs systems (s: f nixpkgs.legacyPackages.${s});
  in {
    packages = forAll (pkgs: {
      default = self.packages.${pkgs.stdenv.hostPlatform.system}.houdini;
      houdini = pkgs.callPackage ./nix/package.nix {};
    });

    nixosModules.default = import ./nix/module.nix {inherit wand;};

    formatter = forAll (pkgs: pkgs.alejandra);
  };
}
