{
  description = "Houdini Club Penguin server, packaged with a NixOS module";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";

    # Only for its play-page templates; the rest of wand is the Docker setup.
    wand = {
      url = "github:solero/wand";
      flake = false;
    };

    # Our dash fork: the sign-up, avatar and password web services.
    dash = {
      url = "github:UberM1/dash/nix";
      flake = false;
    };

    # The AS3 client's game assets. An input rather than a submodule, so the
    # store keeps one copy per assets revision, not one per commit here.
    vanilla-media = {
      url = "git+https://git.solero.me/solero/vanilla-media.git";
      flake = false;
    };

    # Card-Jitsu Snow's game server; wand runs it next to Houdini as well.
    snowflake = {
      url = "github:Lekuruu/snowflake";
      flake = false;
    };
  };

  outputs = {
    self,
    nixpkgs,
    wand,
    dash,
    vanilla-media,
    snowflake,
  }: let
    systems = ["x86_64-linux" "aarch64-linux" "aarch64-darwin" "x86_64-darwin"];
    forAll = f: nixpkgs.lib.genAttrs systems (s: f nixpkgs.legacyPackages.${s});
  in {
    packages = forAll (pkgs: {
      default = self.packages.${pkgs.stdenv.hostPlatform.system}.houdini;
      houdini = pkgs.callPackage ./nix/package.nix {};
      dash = pkgs.callPackage ./nix/dash.nix {src = dash;};
      ruffle-web = pkgs.callPackage ./nix/ruffle.nix {};
      snowflake = pkgs.callPackage ./nix/snowflake.nix {src = snowflake;};
    });

    nixosModules.default = import ./nix/module.nix {
      inherit wand vanilla-media;
      dashSrc = dash;
      snowflakeSrc = snowflake;
    };

    formatter = forAll (pkgs: pkgs.alejandra);
  };
}
