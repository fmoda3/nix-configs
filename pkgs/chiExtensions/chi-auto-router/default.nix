{ buildChiExtension }:

buildChiExtension {
  pname = "chi-auto-router";
  version = "0.1.0";
  src = ./extension;
  entryPoint = "chi-auto-router.ex";
}
