{ lib
, buildChiExtension
, sessionNaming ? true
}:

buildChiExtension {
  pname = "chi-rex";
  version = "0.1.0";
  src = ./extension;
  entryPoint = "chi-rex.ex";

  postInstall = ''
    substituteInPlace "$out/chi-rex.ex" \
      --replace-fail @sessionNaming@ ${lib.boolToString sessionNaming}
  '';
}
