# Houdini has no setup.py: it runs from its source tree, so the package is the
# tree plus a Python env, wrapped as `houdini` and `houdini-adduser`.
{
  lib,
  callPackage,
  makeWrapper,
  stdenvNoCC,
}: let
  python = callPackage ./python.nix {};

  env = python.withPackages (ps:
    with ps; [
      bcrypt
      cacheout
      defusedxml
      gino
      pytz
      redis
      ujson
      uvloop
    ]);
in
  stdenvNoCC.mkDerivation {
    pname = "houdini";
    version = "unstable";

    src = lib.fileset.toSource {
      root = ../.;
      fileset = lib.fileset.unions [../bootstrap.py ../houdini ../houdini.sql];
    };

    nativeBuildInputs = [makeWrapper];

    installPhase = ''
      mkdir -p $out/share/houdini $out/bin
      cp -r bootstrap.py houdini houdini.sql $out/share/houdini/

      makeWrapper ${env}/bin/python $out/bin/houdini \
        --add-flags $out/share/houdini/bootstrap.py \
        --prefix PYTHONPATH : $out/share/houdini
      makeWrapper ${env}/bin/python $out/bin/houdini-adduser \
        --add-flags "-m houdini.adduser" \
        --prefix PYTHONPATH : $out/share/houdini
    '';

    passthru = {inherit env;};

    meta = {
      description = "Club Penguin private server";
      homepage = "https://github.com/solero/houdini";
      license = lib.licenses.mit;
      mainProgram = "houdini";
      platforms = lib.platforms.unix;
    };
  }
