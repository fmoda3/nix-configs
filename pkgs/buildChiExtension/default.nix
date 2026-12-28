{ lib, stdenvNoCC }:

{ entryPoint ? "index.ex", ... }@args:

stdenvNoCC.mkDerivation ((removeAttrs args [ "entryPoint" ]) // {
  # Chi compiles extension source in memory when it loads the entry file.
  dontBuild = true;

  installPhase = ''
    runHook preInstall

    test -f ${lib.escapeShellArg entryPoint}
    mkdir -p "$out"
    cp -R ./. "$out/"

    runHook postInstall
  '';

  passthru = (args.passthru or { }) // { inherit entryPoint; };
})
