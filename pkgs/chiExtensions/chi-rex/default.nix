{ lib
, buildChiExtension
, sessionNaming ? true
}:

buildChiExtension {
  pname = "chi-rex";
  version = "1.0.0";
  src = ./extension;
  entryPoint = "chi-rex.ex";

  # The default of the setting `session_naming`.
  postInstall = ''
    substituteInPlace "$out/chi-rex.ex" \
      --replace-fail @sessionNaming@ ${lib.boolToString sessionNaming}
  '';
}
