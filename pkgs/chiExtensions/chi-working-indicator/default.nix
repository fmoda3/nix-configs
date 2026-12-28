{ buildChiExtension }:

buildChiExtension {
  pname = "chi-working-indicator";
  version = "0.1.0";

  src = ./extension;
  entryPoint = "chi-working-indicator.ex";
}
