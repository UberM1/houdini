# Snowflake: the Card-Jitsu Snow game server, which Houdini does not implement.
# Its own interpreter: it wants SQLAlchemy 2, Houdini's gino needs 1.3.
{
  makeWrapper,
  python3,
  stdenvNoCC,
  src,
}: let
  python = python3.override {
    self = python;
    packageOverrides = pyself: _: {
      txwebsocket = pyself.buildPythonPackage rec {
        pname = "txwebsocket";
        version = "1.1.2";
        format = "wheel";
        src = pyself.fetchPypi {
          inherit pname version format;
          dist = "py3";
          python = "py3";
          hash = "sha256-Bym4sAiNkDPDxbvk+adJesbYxRUS0B0EUYrvvndxauY=";
        };
        dependencies = [pyself.twisted pyself.six];
      };
    };
  };

  env = python.withPackages (ps:
    with ps; [
      psycopg
      # SQLAlchemy 2.0 maps postgresql:// to psycopg2; upstream pins 2.1.
      psycopg2
      pyopenssl
      python-dotenv
      redis
      service-identity
      six
      sqlalchemy
      twisted
      txwebsocket
    ]);
in
  stdenvNoCC.mkDerivation {
    pname = "snowflake";
    version = "unstable";
    inherit src;

    nativeBuildInputs = [makeWrapper];

    # Twisted listens on every interface by default; the module picks one.
    postPatch = ''
      substituteInPlace app/protocols/metaplace/world.py \
        --replace-fail "reactor.listenTCP(port, self)" \
          "reactor.listenTCP(port, self, interface=__import__('os').environ.get('LISTEN_ADDRESS', '''))"
      # The module's coinMultiplier, so Snow pays like the other multiplayer games.
      for f in app/engine/game.py app/engine/tusk.py; do
        substituteInPlace $f --replace-fail \
          "coins = self.coins * (2 if double_coins else 1)" \
          "coins = self.coins * (2 if double_coins else 1) * int(__import__('os').environ.get('COIN_MULTIPLIER', '1'))"
      done
    '';

    installPhase = ''
      mkdir -p $out/share/snowflake $out/bin
      cp -r app config.py main.py $out/share/snowflake/
      makeWrapper ${env}/bin/python $out/bin/snowflake \
        --add-flags $out/share/snowflake/main.py \
        --prefix PYTHONPATH : $out/share/snowflake
    '';

    passthru = {inherit env;};
    meta.mainProgram = "snowflake";
  }
