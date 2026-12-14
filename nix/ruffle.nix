# Ruffle's self-hosted web build: the Flash emulator the play page loads, so
# players need no Flash plugin.
{
  lib,
  fetchurl,
  stdenvNoCC,
}:
stdenvNoCC.mkDerivation rec {
  pname = "ruffle-web";
  version = "0.8.0";

  src = fetchurl {
    url = "https://registry.npmjs.org/@ruffle-rs/ruffle/-/ruffle-${version}.tgz";
    hash = "sha256-M+NtshimlyO/kmPMrdyr8qjPWdRjTij6iaYNaWk1c2M=";
  };

  installPhase = ''
    mkdir -p $out
    cp ruffle.js ./*.wasm LICENSE_* $out/
  '';

  meta = {
    description = "Flash Player emulator, self-hosted web build";
    homepage = "https://ruffle.rs";
    license = with lib.licenses; [mit asl20];
    platforms = lib.platforms.all;
  };
}
