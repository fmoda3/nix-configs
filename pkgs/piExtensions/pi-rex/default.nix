{ lib
, buildPiExtension
  # When true, Rex tells the agent to rename the Rex session after its task.
  # Keep in sync with the flag in the rex skill stub (home/rex).
, sessionNaming ? true
}:

buildPiExtension {
  pname = "pi-rex";
  version = "0.1.0";

  src = ./extension;

  postInstallCommands = ''
    substituteInPlace $out/index.ts \
      --replace-fail @sessionNaming@ ${lib.boolToString sessionNaming}
  '';
}
