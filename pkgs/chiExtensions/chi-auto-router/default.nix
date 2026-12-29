{ buildChiExtension }:

buildChiExtension {
  pname = "chi-auto-router";
  version = "1.0.0";
  src = ./extension;
  entryPoint = "chi-auto-router.ex";
}
