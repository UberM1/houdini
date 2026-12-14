# dash: the web side Houdini leaves out (sign-up with the paper doll and the
# captcha, avatars, password reset). It also runs from its source tree.
{
  lib,
  callPackage,
  makeWrapper,
  stdenvNoCC,
  src,
}: let
  python = callPackage ./python.nix {};

  env = python.withPackages (ps:
    with ps; [
      aiohttp
      bcrypt
      fast-autocomplete
      gino
      jinja2
      levenshtein
      pillow
      python-i18n
      pyyaml
      redis
      sanic
      sanic-session
      stegano
      websockets
    ]);
in
  stdenvNoCC.mkDerivation {
    pname = "dash";
    version = "unstable";
    inherit src;

    nativeBuildInputs = [makeWrapper];

    # Templates, captcha images, locales and word lists are read relative to
    # the working directory, so the module runs it from a tree built on this.
    installPhase = ''
      mkdir -p $out/share/dash $out/bin
      cp -r bootstrap.py dash locale autocomplete $out/share/dash/

      makeWrapper ${env}/bin/python $out/bin/dash \
        --add-flags bootstrap.py \
        --prefix PYTHONPATH : $out/share/dash
    '';

    passthru = {inherit env;};

    meta = {
      description = "Web services for Houdini: registration, avatars, password reset";
      homepage = "https://github.com/solero/dash";
      license = lib.licenses.mit;
      mainProgram = "dash";
      platforms = lib.platforms.unix;
    };
  }
