# Houdini has no setup.py: it runs from its source tree, so the package is the
# tree plus a Python env, wrapped as `houdini` and `houdini-adduser`.
{
  lib,
  python3,
  makeWrapper,
  stdenvNoCC,
}: let
  python = python3.override {
    self = python;
    packageOverrides = pyself: _: {
      # gino needs < 1.4, and nixpkgs' sqlalchemy_1_3 actually ships 1.4 code.
      # Replacing sqlalchemy itself keeps a 2.x from shadowing it on the path.
      sqlalchemy = pyself.buildPythonPackage rec {
        pname = "SQLAlchemy";
        version = "1.3.24";
        format = "setuptools";
        src = pyself.fetchPypi {
          inherit pname version;
          hash = "sha256-67t3fL+TEjWbiXv4G6ANrg9ctp+6KhgmXcwYpvXvdRk=";
        };
        env.DISABLE_SQLALCHEMY_CEXT = "1";
        doCheck = false;
        pythonImportsCheck = ["sqlalchemy"];
      };

      # gino is pinned to SQLAlchemy < 1.4 and is not in nixpkgs.
      gino = pyself.buildPythonPackage rec {
        pname = "gino";
        version = "1.0.1";
        format = "setuptools";
        src = pyself.fetchPypi {
          inherit pname version;
          hash = "sha256-/kGJ6C/p0gxKXwP8d1+5HBaAYcUXa0yVYjyu7yIxYVA=";
        };
        propagatedBuildInputs = [pyself.asyncpg pyself.sqlalchemy];
        doCheck = false;
        pythonImportsCheck = ["gino"];
      };

      cacheout = pyself.buildPythonPackage rec {
        pname = "cacheout";
        version = "0.17.0";
        pyproject = true;
        src = pyself.fetchPypi {
          inherit pname version;
          hash = "sha256-OObq1YKOcY6EUQKf6bbAxvnKNRzzIcc/jga2DkryetE=";
        };
        build-system = [pyself.setuptools];
        doCheck = false;
        pythonImportsCheck = ["cacheout"];
      };
    };
  };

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
